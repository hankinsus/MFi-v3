import Foundation

/// Which credential bytes actually drive MFi signing.
/// Order is fixed: imported Keychain material, then the build's bundled files, then none.
public enum MFiCredentialSource: String, Equatable, Sendable {
    case imported
    case bundled
    case none
}

public enum MFiCredentialValidationError: Error, Equatable, Sendable {
    case empty
    case tooLarge
    case unreadable
    case notCertificate
    case noLeaf
    case multipleMatchingLeaves
    case notP256PrivateKey
    case encryptedPrivateKey
    case keyMismatch
    case incomplete
    case ambiguous
}

public enum MFiCertificateValidity: Equatable, Sendable {
    case valid
    case notYetValid
    case expired
}

public struct MFiCertificateSummary: Equatable, Sendable {
    public var subject: String
    public var serialHex: String
    public var notBefore: Date
    public var notAfter: Date

    public func validity(at date: Date) -> MFiCertificateValidity {
        if date < notBefore { return .notYetValid }
        if date > notAfter { return .expired }
        return .valid
    }
}

/// Certificate container is DER PKCS#7. Private key is unencrypted DER PKCS#8.
public struct MFiCredentialParts: Equatable, Sendable {
    public var certificateContainer: Data?
    public var privateKeyPKCS8: Data?

    public init(certificateContainer: Data? = nil, privateKeyPKCS8: Data? = nil) {
        self.certificateContainer = certificateContainer
        self.privateKeyPKCS8 = privateKeyPKCS8
    }
}

public struct MFiValidatedCredentials: Equatable, Sendable {
    public var certificateContainer: Data
    public var privateKeyPKCS8: Data
    public var summary: MFiCertificateSummary
}

public struct MFiCredentialAvailability: Equatable, Sendable {
    public var source: MFiCredentialSource
    public var summary: MFiCertificateSummary?
    public var importedStored: Bool
    public var importedUsable: Bool
    public var bundledAvailable: Bool

    public static let empty = MFiCredentialAvailability(
        source: .none,
        summary: nil,
        importedStored: false,
        importedUsable: false,
        bundledAvailable: false
    )
}

public enum MFiCredentialLogic {
    public static let maxIdentityBytes = 16 * 1024
    public static let maxArchiveBytes = 64 * 1024

    /// Pull a certificate and/or private key out of DER, PEM text, or a zip of those files.
    /// A PKCS#7 container is kept byte-for-byte. A lone certificate is wrapped so the signer can read it.
    public static func extractParts(from data: Data, filename: String? = nil) throws -> MFiCredentialParts {
        if data.isEmpty { throw MFiCredentialValidationError.empty }
        let loweredName = filename?.lowercased() ?? ""
        let looksLikeZip = data.count >= 4 && data[0] == 0x50 && data[1] == 0x4B
            && (data[2] == 0x03 || data[2] == 0x05 || data[2] == 0x07)
        if looksLikeZip || loweredName.hasSuffix(".zip") {
            if data.count > maxArchiveBytes { throw MFiCredentialValidationError.tooLarge }
            guard let entries = MFiArchive.entries(in: data) else {
                throw MFiCredentialValidationError.unreadable
            }
            return try merge(entries: entries)
        }

        if data.count > maxTextBytes { throw MFiCredentialValidationError.tooLarge }
        if let text = String(data: data, encoding: .utf8), text.contains("-----BEGIN ") {
            return try parts(fromPEM: text)
        }
        if data.count > maxIdentityBytes { throw MFiCredentialValidationError.tooLarge }
        return try parts(fromDER: data, filename: loweredName)
    }

    public static func validate(
        certificateContainer: Data,
        privateKey: Data
    ) throws -> MFiValidatedCredentials {
        if certificateContainer.isEmpty || privateKey.isEmpty {
            throw MFiCredentialValidationError.empty
        }
        if certificateContainer.count > maxIdentityBytes || privateKey.count > maxIdentityBytes {
            throw MFiCredentialValidationError.tooLarge
        }
        let parsedKey = try parsePrivateKey(privateKey)
        let container = try pkcs7Container(from: certificateContainer)
        if container.count > maxIdentityBytes { throw MFiCredentialValidationError.tooLarge }
        let certs = try certificates(in: container)
        guard let publicPoint = p256UncompressedPublicKey(scalar: parsedKey.scalar) else {
            throw MFiCredentialValidationError.notP256PrivateKey
        }

        var matches: [ParsedCertificate] = []
        var sawP256Leaf = false
        for cert in certs {
            if cert.isCA { continue }
            guard cert.publicPoint.count == 65 else { continue }
            sawP256Leaf = true
            if cert.publicPoint == publicPoint {
                matches.append(cert)
            }
        }
        if matches.count > 1 { throw MFiCredentialValidationError.multipleMatchingLeaves }
        guard let leaf = matches.first else {
            throw sawP256Leaf ? MFiCredentialValidationError.keyMismatch : MFiCredentialValidationError.noLeaf
        }
        return MFiValidatedCredentials(
            certificateContainer: container,
            privateKeyPKCS8: parsedKey.pkcs8,
            summary: MFiCertificateSummary(
                subject: leaf.subject,
                serialHex: leaf.serialHex,
                notBefore: leaf.notBefore,
                notAfter: leaf.notAfter
            )
        )
    }

    /// Uncompressed SEC1 point `04 || X || Y` for a 32-byte scalar, or nil when the scalar is out of range.
    public static func p256UncompressedPublicKey(scalar: Data) -> Data? {
        guard scalar.count == 32 else { return nil }
        let bytes = [UInt8](scalar)
        if !scalarIsInRange(bytes) { return nil }
        guard let point = P256.basePoint(scalar: bytes) else { return nil }
        var out = Data([0x04])
        out.append(contentsOf: P256.beBytes(point.x))
        out.append(contentsOf: P256.beBytes(point.y))
        return out
    }

    public static func resolveAvailability(
        importedCertificate: Data?,
        importedPrivateKey: Data?,
        bundledCertificate: Data?,
        bundledPrivateKey: Data?
    ) -> MFiCredentialAvailability {
        let importedStored = !(importedCertificate?.isEmpty ?? true) && !(importedPrivateKey?.isEmpty ?? true)
        var importedUsable = false
        var importedSummary: MFiCertificateSummary?
        if let cert = importedCertificate, let key = importedPrivateKey,
           let validated = try? validate(certificateContainer: cert, privateKey: key) {
            importedUsable = true
            importedSummary = validated.summary
        }

        var bundledSummary: MFiCertificateSummary?
        if let cert = bundledCertificate, let key = bundledPrivateKey,
           let validated = try? validate(certificateContainer: cert, privateKey: key) {
            bundledSummary = validated.summary
        }
        let bundledAvailable = bundledSummary != nil

        if importedUsable {
            return MFiCredentialAvailability(
                source: .imported,
                summary: importedSummary,
                importedStored: true,
                importedUsable: true,
                bundledAvailable: bundledAvailable
            )
        }
        if bundledAvailable {
            return MFiCredentialAvailability(
                source: .bundled,
                summary: bundledSummary,
                importedStored: importedStored,
                importedUsable: false,
                bundledAvailable: true
            )
        }
        return MFiCredentialAvailability(
            source: .none,
            summary: nil,
            importedStored: importedStored,
            importedUsable: false,
            bundledAvailable: false
        )
    }

    public static func preferredMaterial(
        importedCertificate: Data?,
        importedPrivateKey: Data?,
        bundledCertificate: Data?,
        bundledPrivateKey: Data?
    ) -> (source: MFiCredentialSource, certificate: Data, privateKey: Data)? {
        if let cert = importedCertificate, let key = importedPrivateKey,
           (try? validate(certificateContainer: cert, privateKey: key)) != nil {
            return (.imported, cert, key)
        }
        if let cert = bundledCertificate, let key = bundledPrivateKey,
           (try? validate(certificateContainer: cert, privateKey: key)) != nil {
            return (.bundled, cert, key)
        }
        return nil
    }

    private static let maxTextBytes = 48 * 1024

    private static func merge(entries: [MFiArchive.Entry]) throws -> MFiCredentialParts {
        var combined = MFiCredentialParts()
        for entry in entries {
            let name = entry.name.lowercased()
            if name.hasSuffix("/") || name.contains("__macosx") || name.hasSuffix(".ds_store") {
                continue
            }
            if entry.data.isEmpty { continue }
            let parts = try extractParts(from: entry.data, filename: entry.name)
            combined = try unite(combined, parts)
        }
        return combined
    }

    /// Keeps a single PKCS#7 container verbatim. Two certificate files are repacked together.
    private static func unite(_ lhs: MFiCredentialParts, _ rhs: MFiCredentialParts) throws -> MFiCredentialParts {
        let containers = [lhs.certificateContainer, rhs.certificateContainer].compactMap { $0 }
        let container: Data?
        if containers.count == 1 {
            container = containers[0]
        } else if containers.count == 2 {
            let certs = try containers.flatMap { try certificates(in: pkcs7Container(from: $0)).map(\.raw) }
            let packed = wrapCertificates(certs)
            if packed.count > maxIdentityBytes { throw MFiCredentialValidationError.tooLarge }
            container = packed
        } else {
            container = nil
        }
        let keys = [lhs.privateKeyPKCS8, rhs.privateKeyPKCS8].compactMap { $0 }
        if keys.count > 1 { throw MFiCredentialValidationError.ambiguous }
        return MFiCredentialParts(certificateContainer: container, privateKeyPKCS8: keys.first)
    }

    private static func parts(fromPEM text: String) throws -> MFiCredentialParts {
        let blocks = pemBlocks(in: text)
        if blocks.isEmpty { throw MFiCredentialValidationError.unreadable }
        var certs: [Data] = []
        var pkcs7: Data?
        var keys: [Data] = []
        for block in blocks {
            let label = block.label.uppercased()
            if label.contains("ENCRYPTED") { throw MFiCredentialValidationError.encryptedPrivateKey }
            if label.contains("PRIVATE KEY") {
                if label.contains("RSA") { throw MFiCredentialValidationError.notP256PrivateKey }
                let parsed = try parsePrivateKey(block.der, allowSEC1: true)
                keys.append(parsed.pkcs8)
                continue
            }
            if label.contains("PKCS7") || label.contains("PKCS #7") {
                if pkcs7 != nil || !certs.isEmpty { throw MFiCredentialValidationError.ambiguous }
                pkcs7 = block.der
                continue
            }
            if label.contains("CERTIFICATE") {
                if pkcs7 != nil { throw MFiCredentialValidationError.ambiguous }
                certs.append(block.der)
                continue
            }
            throw MFiCredentialValidationError.unreadable
        }
        if keys.count > 1 { throw MFiCredentialValidationError.ambiguous }
        let container: Data?
        if let pkcs7 {
            container = try pkcs7Container(from: pkcs7)
        } else if certs.isEmpty {
            container = nil
        } else {
            container = wrapCertificates(certs)
        }
        if let container, container.count > maxIdentityBytes { throw MFiCredentialValidationError.tooLarge }
        if let key = keys.first, key.count > maxIdentityBytes { throw MFiCredentialValidationError.tooLarge }
        return MFiCredentialParts(certificateContainer: container, privateKeyPKCS8: keys.first)
    }

    private static func parts(fromDER data: Data, filename: String) throws -> MFiCredentialParts {
        if containerStartsWithSignedData(data) {
            _ = try certificates(in: data)
            return MFiCredentialParts(certificateContainer: data, privateKeyPKCS8: nil)
        }
        do {
            let key = try parsePrivateKey(data, allowSEC1: true)
            return MFiCredentialParts(certificateContainer: nil, privateKeyPKCS8: key.pkcs8)
        } catch MFiCredentialValidationError.encryptedPrivateKey {
            throw MFiCredentialValidationError.encryptedPrivateKey
        } catch {
            // Not a private key. A certificate is tried next.
        }
        if (try? parseCertificate(data)) != nil {
            let wrapped = wrapCertificates([data])
            if wrapped.count > maxIdentityBytes { throw MFiCredentialValidationError.tooLarge }
            return MFiCredentialParts(certificateContainer: wrapped, privateKeyPKCS8: nil)
        }
        if filename.hasSuffix(".pk8") || filename.hasSuffix(".key") {
            throw MFiCredentialValidationError.notP256PrivateKey
        }
        throw MFiCredentialValidationError.notCertificate
    }

    private static func pkcs7Container(from data: Data) throws -> Data {
        if containerStartsWithSignedData(data) {
            _ = try certificates(in: data)
            return data
        }
        if (try? parseCertificate(data)) != nil {
            return wrapCertificates([data])
        }
        throw MFiCredentialValidationError.notCertificate
    }

    private static func containerStartsWithSignedData(_ data: Data) -> Bool {
        guard let root = try? DER.read(data, at: 0), root.tag == 0x30, root.end == data.count else { return false }
        guard let oid = try? DER.read(data, at: root.valueStart), oid.tag == 0x06 else { return false }
        return data.subdata(in: oid.valueStart..<oid.valueEnd) == Data(MFiOID.signedData)
    }
}

// MARK: - Archive (store + raw deflate)

enum MFiArchive {
    struct Entry: Equatable {
        var name: String
        var data: Data
    }

    static func entries(in data: Data) -> [Entry]? {
        guard let eocd = findEOCD(data) else { return nil }
        guard eocd + 22 <= data.count else { return nil }
        let entryCount = u16(data, eocd + 10)
        let cdSize = u32(data, eocd + 12)
        let cdOffset = u32(data, eocd + 16)
        if entryCount > 32 || cdSize > data.count || cdOffset > data.count || cdOffset + cdSize > data.count {
            return nil
        }
        var cursor = cdOffset
        let cdEnd = cdOffset + cdSize
        var found: [Entry] = []
        var total = 0
        for _ in 0..<entryCount {
            if cursor + 46 > cdEnd { return nil }
            if u32(data, cursor) != 0x02014B50 { return nil }
            let method = u16(data, cursor + 10)
            let crc = UInt32(u32(data, cursor + 16))
            let compSize = u32(data, cursor + 20)
            let uncompSize = u32(data, cursor + 24)
            let nameLen = u16(data, cursor + 28)
            let extraLen = u16(data, cursor + 30)
            let commentLen = u16(data, cursor + 32)
            let localOffset = u32(data, cursor + 42)
            if compSize == 0xFFFFFFFF || uncompSize == 0xFFFFFFFF || localOffset == 0xFFFFFFFF {
                return nil
            }
            let nameStart = cursor + 46
            if nameStart + nameLen + extraLen + commentLen > cdEnd { return nil }
            let nameData = data.subdata(in: nameStart..<(nameStart + nameLen))
            let name = String(data: nameData, encoding: .utf8)
                ?? String(data: nameData, encoding: .isoLatin1)
                ?? ""
            cursor = nameStart + nameLen + extraLen + commentLen
            if uncompSize > MFiCredentialLogic.maxIdentityBytes { return nil }
            guard let payload = readLocal(data, offset: localOffset, compSize: compSize, method: method, expectedSize: uncompSize, crc: crc) else {
                return nil
            }
            total += payload.count
            if total > MFiCredentialLogic.maxArchiveBytes { return nil }
            found.append(Entry(name: name, data: payload))
        }
        return found
    }

    static func inflate(_ data: Data, maxOutput: Int) -> Data? {
        var reader = BitReader(bytes: [UInt8](data))
        var output: [UInt8] = []
        output.reserveCapacity(min(maxOutput, 1024))
        while true {
            guard let bfinal = reader.readLSB(1), let btype = reader.readLSB(2) else { return nil }
            switch btype {
            case 0:
                reader.align()
                guard let len = reader.readLSB(16), let nlen = reader.readLSB(16) else { return nil }
                if len != (nlen ^ 0xFFFF) || output.count + len > maxOutput { return nil }
                guard let stored = reader.readBytes(len) else { return nil }
                output.append(contentsOf: stored)
            case 1:
                if !inflateCodes(reader: &reader, lit: fixedLiteralCodes, dist: fixedDistanceCodes, output: &output, maxOutput: maxOutput) {
                    return nil
                }
            case 2:
                guard let trees = dynamicTrees(reader: &reader) else { return nil }
                if !inflateCodes(reader: &reader, lit: trees.lit, dist: trees.dist, output: &output, maxOutput: maxOutput) {
                    return nil
                }
            default:
                return nil
            }
            if bfinal == 1 { break }
        }
        return Data(output)
    }

    private static func readLocal(
        _ data: Data,
        offset: Int,
        compSize: Int,
        method: Int,
        expectedSize: Int,
        crc: UInt32
    ) -> Data? {
        if offset < 0 || offset + 30 > data.count { return nil }
        if u32(data, offset) != 0x04034B50 { return nil }
        let nameLen = u16(data, offset + 26)
        let extraLen = u16(data, offset + 28)
        let start = offset + 30 + nameLen + extraLen
        if compSize < 0 || start + compSize > data.count { return nil }
        let compressed = data.subdata(in: start..<(start + compSize))
        let raw: Data?
        switch method {
        case 0:
            raw = compressed
        case 8:
            raw = inflate(compressed, maxOutput: expectedSize)
        default:
            raw = nil
        }
        guard let raw, raw.count == expectedSize else { return nil }
        if crc != 0 && crc32(raw) != crc { return nil }
        return raw
    }

    private static func findEOCD(_ data: Data) -> Int? {
        if data.count < 22 { return nil }
        let lower = max(0, data.count - (22 + 65535))
        var index = data.count - 22
        while index >= lower {
            if data[index] == 0x50 && data[index + 1] == 0x4B && data[index + 2] == 0x05 && data[index + 3] == 0x06 {
                return index
            }
            if index == 0 { break }
            index -= 1
        }
        return nil
    }

    private static func u16(_ data: Data, _ offset: Int) -> Int {
        Int(data[offset]) | (Int(data[offset + 1]) << 8)
    }

    private static func u32(_ data: Data, _ offset: Int) -> Int {
        Int(data[offset])
            | (Int(data[offset + 1]) << 8)
            | (Int(data[offset + 2]) << 16)
            | (Int(data[offset + 3]) << 24)
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                if crc & 1 == 1 {
                    crc = (crc >> 1) ^ 0xEDB8_8320
                } else {
                    crc >>= 1
                }
            }
        }
        return ~crc
    }
}

// MARK: - DER

private struct TLV {
    var start: Int
    var tag: UInt8
    var valueStart: Int
    var valueEnd: Int
    var end: Int

    func value(in data: Data) -> Data {
        data.subdata(in: valueStart..<valueEnd)
    }

    func raw(in data: Data) -> Data {
        data.subdata(in: start..<end)
    }
}

private enum DER {
    static func read(_ data: Data, at offset: Int) throws -> TLV {
        if offset < 0 || offset + 2 > data.count { throw MFiCredentialValidationError.unreadable }
        let tag = data[offset]
        let first = data[offset + 1]
        var cursor = offset + 2
        let length: Int
        if first & 0x80 == 0 {
            length = Int(first)
        } else {
            let octets = Int(first & 0x7F)
            if octets == 0 || octets > 3 || cursor + octets > data.count {
                throw MFiCredentialValidationError.unreadable
            }
            var value = 0
            for _ in 0..<octets {
                value = (value << 8) | Int(data[cursor])
                cursor += 1
            }
            length = value
        }
        if length < 0 || cursor + length > data.count { throw MFiCredentialValidationError.unreadable }
        return TLV(start: offset, tag: tag, valueStart: cursor, valueEnd: cursor + length, end: cursor + length)
    }

    static func children(_ data: Data, of parent: TLV) throws -> [TLV] {
        var items: [TLV] = []
        var cursor = parent.valueStart
        while cursor < parent.valueEnd {
            let child = try read(data, at: cursor)
            if child.end > parent.valueEnd { throw MFiCredentialValidationError.unreadable }
            items.append(child)
            cursor = child.end
        }
        if cursor != parent.valueEnd { throw MFiCredentialValidationError.unreadable }
        return items
    }

    static func tl(_ tag: UInt8, _ body: Data) -> Data {
        var out = Data([tag])
        let length = body.count
        if length < 128 {
            out.append(UInt8(length))
        } else if length < 256 {
            out.append(0x81)
            out.append(UInt8(length))
        } else {
            out.append(0x82)
            out.append(UInt8((length >> 8) & 0xFF))
            out.append(UInt8(length & 0xFF))
        }
        out.append(body)
        return out
    }

    static func sequence(_ parts: Data...) -> Data { tl(0x30, parts.reduce(Data(), +)) }
    static func set(_ parts: Data...) -> Data { tl(0x31, parts.reduce(Data(), +)) }
    static func oid(_ body: [UInt8]) -> Data { tl(0x06, Data(body)) }
    static func octet(_ body: Data) -> Data { tl(0x04, body) }
    static func bitString(_ body: Data) -> Data { tl(0x03, Data([0x00]) + body) }
    static func utf8(_ text: String) -> Data { tl(0x0C, Data(text.utf8)) }
    static func boolean(_ value: Bool) -> Data { Data([0x01, 0x01, value ? 0xFF : 0x00]) }
    static func null() -> Data { Data([0x05, 0x00]) }

    static func integer(_ magnitude: [UInt8]) -> Data {
        var bytes = magnitude
        while bytes.count > 1 && bytes[0] == 0 { bytes.removeFirst() }
        if bytes.isEmpty { bytes = [0] }
        if bytes[0] & 0x80 != 0 { bytes.insert(0, at: 0) }
        return tl(0x02, Data(bytes))
    }

    static func explicit(_ number: UInt8, _ inner: Data) -> Data {
        tl(0xA0 | number, inner)
    }
}

private enum MFiOID {
    static let signedData: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x02]
    static let dataContent: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x01]
    static let sha256: [UInt8] = [0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01]
    static let ecPublicKey: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01]
    static let prime256v1: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07]
    static let basicConstraints: [UInt8] = [0x55, 0x1D, 0x13]
}

private struct ParsedCertificate {
    var raw: Data
    var serialHex: String
    var subject: String
    var notBefore: Date
    var notAfter: Date
    var publicPoint: Data
    var isCA: Bool
}

private struct ParsedPrivateKey {
    var pkcs8: Data
    var scalar: Data
}

private struct PEMBlock {
    var label: String
    var der: Data
}

private func pemBlocks(in text: String) -> [PEMBlock] {
    var blocks: [PEMBlock] = []
    var rest = text[...]
    while let begin = rest.range(of: "-----BEGIN ") {
        let after = rest[begin.upperBound...]
        guard let endMark = after.range(of: "-----") else { break }
        let label = String(after[..<endMark.lowerBound])
        let bodyStart = endMark.upperBound
        let footer = "-----END \(label)-----"
        guard let footerRange = rest.range(of: footer, range: bodyStart..<rest.endIndex) else { break }
        let body = String(rest[bodyStart..<footerRange.lowerBound])
        if let der = Data(base64Encoded: body, options: .ignoreUnknownCharacters), !der.isEmpty {
            blocks.append(PEMBlock(label: label, der: der))
        }
        rest = rest[footerRange.upperBound...]
    }
    return blocks
}

private func certificates(in pkcs7: Data) throws -> [ParsedCertificate] {
    guard let root = try? DER.read(pkcs7, at: 0), root.tag == 0x30, root.end == pkcs7.count else {
        throw MFiCredentialValidationError.notCertificate
    }
    let top = try DER.children(pkcs7, of: root)
    guard top.count >= 2, top[0].tag == 0x06, top[1].tag == 0xA0 else {
        throw MFiCredentialValidationError.notCertificate
    }
    guard pkcs7.subdata(in: top[0].valueStart..<top[0].valueEnd) == Data(MFiOID.signedData) else {
        throw MFiCredentialValidationError.notCertificate
    }
    guard let signed = try? DER.read(pkcs7, at: top[1].valueStart), signed.tag == 0x30 else {
        throw MFiCredentialValidationError.notCertificate
    }
    let fields = try DER.children(pkcs7, of: signed)
    guard fields.count >= 3, fields[0].tag == 0x02, fields[1].tag == 0x31, fields[2].tag == 0x30 else {
        throw MFiCredentialValidationError.notCertificate
    }
    guard let certSet = fields.dropFirst(3).first(where: { $0.tag == 0xA0 }) else {
        throw MFiCredentialValidationError.noLeaf
    }
    var parsed: [ParsedCertificate] = []
    var cursor = certSet.valueStart
    while cursor < certSet.valueEnd {
        let element = try DER.read(pkcs7, at: cursor)
        if element.end > certSet.valueEnd { throw MFiCredentialValidationError.notCertificate }
        if element.tag == 0x30 {
            guard let cert = try? parseCertificate(element.raw(in: pkcs7)) else {
                throw MFiCredentialValidationError.notCertificate
            }
            parsed.append(cert)
        }
        cursor = element.end
    }
    if parsed.isEmpty { throw MFiCredentialValidationError.noLeaf }
    return parsed
}

private func wrapCertificates(_ certs: [Data]) -> Data {
    let digestAlg = DER.sequence(DER.oid(MFiOID.sha256))
    let encap = DER.sequence(DER.oid(MFiOID.dataContent))
    let certBody = certs.reduce(Data(), +)
    let certSet = DER.tl(0xA0, certBody)
    let signed = DER.sequence(
        DER.integer([1]),
        DER.set(digestAlg),
        encap,
        certSet,
        DER.set()
    )
    return DER.sequence(DER.oid(MFiOID.signedData), DER.explicit(0, signed))
}

private func parseCertificate(_ data: Data) throws -> ParsedCertificate {
    guard let root = try? DER.read(data, at: 0), root.tag == 0x30, root.end == data.count else {
        throw MFiCredentialValidationError.notCertificate
    }
    let outer = try DER.children(data, of: root)
    guard outer.count >= 3, outer[0].tag == 0x30 else { throw MFiCredentialValidationError.notCertificate }
    let tbs = try DER.children(data, of: outer[0])
    var index = 0
    if index < tbs.count && tbs[index].tag == 0xA0 { index += 1 }
    guard index + 5 < tbs.count else { throw MFiCredentialValidationError.notCertificate }
    guard tbs[index].tag == 0x02 else { throw MFiCredentialValidationError.notCertificate }
    let serial = serialHex(data.subdata(in: tbs[index].valueStart..<tbs[index].valueEnd))
    index += 1
    guard tbs[index].tag == 0x30 else { throw MFiCredentialValidationError.notCertificate }
    index += 1
    guard tbs[index].tag == 0x30 else { throw MFiCredentialValidationError.notCertificate }
    index += 1
    guard tbs[index].tag == 0x30 else { throw MFiCredentialValidationError.notCertificate }
    let validity = try DER.children(data, of: tbs[index])
    guard validity.count == 2,
          let notBefore = parseTime(validity[0], in: data),
          let notAfter = parseTime(validity[1], in: data) else {
        throw MFiCredentialValidationError.notCertificate
    }
    index += 1
    guard tbs[index].tag == 0x30 else { throw MFiCredentialValidationError.notCertificate }
    let subject = try distinguishedName(data, tbs[index])
    index += 1
    guard tbs[index].tag == 0x30 else { throw MFiCredentialValidationError.notCertificate }
    let point = try subjectPublicPoint(data, tbs[index])
    var isCA = false
    for field in tbs.suffix(from: index + 1) where field.tag == 0xA3 {
        isCA = certificateIsCA(data, field)
    }
    return ParsedCertificate(
        raw: data,
        serialHex: serial,
        subject: subject,
        notBefore: notBefore,
        notAfter: notAfter,
        publicPoint: point,
        isCA: isCA
    )
}

private func subjectPublicPoint(_ data: Data, _ spki: TLV) throws -> Data {
    let parts = try DER.children(data, of: spki)
    guard parts.count == 2, parts[0].tag == 0x30, parts[1].tag == 0x03 else {
        throw MFiCredentialValidationError.notCertificate
    }
    let alg = try DER.children(data, of: parts[0])
    guard let oid = alg.first, oid.tag == 0x06,
          data.subdata(in: oid.valueStart..<oid.valueEnd) == Data(MFiOID.ecPublicKey) else {
        return Data()
    }
    if alg.count >= 2 && alg[1].tag == 0x06 {
        let curve = data.subdata(in: alg[1].valueStart..<alg[1].valueEnd)
        if curve != Data(MFiOID.prime256v1) { return Data() }
    }
    let bits = parts[1].value(in: data)
    guard bits.count == 66, bits[0] == 0x00, bits[1] == 0x04 else { return Data() }
    return bits.subdata(in: 1..<66)
}

private func certificateIsCA(_ data: Data, _ extensionsWrapper: TLV) -> Bool {
    guard let seq = try? DER.read(data, at: extensionsWrapper.valueStart), seq.tag == 0x30 else { return false }
    guard let extensions = try? DER.children(data, of: seq) else { return false }
    for ext in extensions where ext.tag == 0x30 {
        guard let fields = try? DER.children(data, of: ext), let oid = fields.first, oid.tag == 0x06 else { continue }
        guard data.subdata(in: oid.valueStart..<oid.valueEnd) == Data(MFiOID.basicConstraints) else { continue }
        guard let octet = fields.last, octet.tag == 0x04 else { return false }
        guard let bc = try? DER.read(data, at: octet.valueStart), bc.tag == 0x30, bc.valueEnd > bc.valueStart else {
            return false
        }
        guard let flag = try? DER.read(data, at: bc.valueStart), flag.tag == 0x01, flag.valueEnd - flag.valueStart == 1 else {
            return false
        }
        return data[flag.valueStart] != 0
    }
    return false
}

private func distinguishedName(_ data: Data, _ name: TLV) throws -> String {
    let rdns = try DER.children(data, of: name)
    var rendered: [String] = []
    for rdn in rdns where rdn.tag == 0x31 {
        let attrs = try DER.children(data, of: rdn)
        var pieces: [String] = []
        for attr in attrs where attr.tag == 0x30 {
            let pair = try DER.children(data, of: attr)
            guard pair.count >= 2, pair[0].tag == 0x06 else { continue }
            let label = attributeLabel(data.subdata(in: pair[0].valueStart..<pair[0].valueEnd))
            let value = stringValue(pair[1], in: data)
            pieces.append("\(label)=\(value)")
        }
        if !pieces.isEmpty { rendered.append(pieces.joined(separator: "+")) }
    }
    return rendered.joined(separator: ", ")
}

private func attributeLabel(_ oid: Data) -> String {
    switch [UInt8](oid) {
    case [0x55, 0x04, 0x03]: return "CN"
    case [0x55, 0x04, 0x06]: return "C"
    case [0x55, 0x04, 0x07]: return "L"
    case [0x55, 0x04, 0x08]: return "ST"
    case [0x55, 0x04, 0x0A]: return "O"
    case [0x55, 0x04, 0x0B]: return "OU"
    case [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x09, 0x01]: return "emailAddress"
    default: return "OID.\(oid.map { String(format: "%02X", $0) }.joined())"
    }
}

private func stringValue(_ tlv: TLV, in data: Data) -> String {
    let raw = tlv.value(in: data)
    switch tlv.tag {
    case 0x0C, 0x13, 0x16, 0x12, 0x14:
        if let text = String(data: raw, encoding: .utf8) { return text }
        return String(data: raw, encoding: .isoLatin1) ?? ""
    case 0x1E:
        return decodeUTF16BE(raw)
    case 0x1C:
        return decodeUTF32BE(raw)
    default:
        return ""
    }
}

private func decodeUTF16BE(_ data: Data) -> String {
    var units: [UInt16] = []
    var index = 0
    while index + 1 < data.count {
        units.append((UInt16(data[index]) << 8) | UInt16(data[index + 1]))
        index += 2
    }
    return String(utf16CodeUnits: units, count: units.count)
}

private func decodeUTF32BE(_ data: Data) -> String {
    var scalars = String.UnicodeScalarView()
    var index = 0
    while index + 3 < data.count {
        let value = (UInt32(data[index]) << 24) | (UInt32(data[index + 1]) << 16)
            | (UInt32(data[index + 2]) << 8) | UInt32(data[index + 3])
        if let scalar = UnicodeScalar(value) { scalars.append(scalar) }
        index += 4
    }
    return String(scalars)
}

private func serialHex(_ content: Data) -> String {
    var bytes = [UInt8](content)
    if bytes.first == 0x00 { bytes.removeFirst() }
    while bytes.count > 1 && bytes.first == 0x00 { bytes.removeFirst() }
    if bytes.isEmpty { return "00" }
    return bytes.map { String(format: "%02X", $0) }.joined()
}

private func parseTime(_ tlv: TLV, in data: Data) -> Date? {
    guard tlv.tag == 0x17 || tlv.tag == 0x18, let text = String(data: tlv.value(in: data), encoding: .ascii) else {
        return nil
    }
    return parseASN1Time(text, generalized: tlv.tag == 0x18)
}

private func parseASN1Time(_ text: String, generalized: Bool) -> Date? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let digits = trimmed.prefix { $0.isNumber }
    guard digits.count >= (generalized ? 14 : 12) else { return nil }
    let zone = trimmed[digits.endIndex...]
    var offsetMinutes = 0
    if zone.hasPrefix("Z") || zone.hasPrefix(".") || zone.hasPrefix(",") {
        if let mark = zone.firstIndex(where: { $0 == "+" || $0 == "-" || $0 == "Z" }) {
            if !applyZone(String(zone[mark...]), into: &offsetMinutes) && zone[mark] != "Z" && !zone.hasPrefix(".") && !zone.hasPrefix(",") {
                return nil
            }
            if (zone.hasPrefix(".") || zone.hasPrefix(",")), let mark = zone.firstIndex(where: { $0 == "+" || $0 == "-" || $0 == "Z" }) {
                if !applyZone(String(zone[mark...]), into: &offsetMinutes) { return nil }
            }
        }
    } else if !zone.isEmpty {
        if !applyZone(String(zone), into: &offsetMinutes) { return nil }
    }
    let chars = Array(digits)
    func take(_ index: Int, _ count: Int) -> Int? {
        guard index + count <= chars.count else { return nil }
        return Int(String(chars[index..<(index + count)]))
    }
    let year: Int
    let base: Int
    if generalized {
        guard let full = take(0, 4) else { return nil }
        year = full
        base = 4
    } else {
        guard let yy = take(0, 2) else { return nil }
        year = yy >= 50 ? 1900 + yy : 2000 + yy
        base = 2
    }
    guard let month = take(base, 2), let day = take(base + 2, 2),
          let hour = take(base + 4, 2), let minute = take(base + 6, 2),
          let second = take(base + 8, 2) else { return nil }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? TimeZone(identifier: "UTC")!
    var parts = DateComponents()
    parts.year = year
    parts.month = month
    parts.day = day
    parts.hour = hour
    parts.minute = minute
    parts.second = second
    guard let date = calendar.date(from: parts) else { return nil }
    return date.addingTimeInterval(TimeInterval(-offsetMinutes * 60))
}

private func applyZone(_ zone: String, into minutes: inout Int) -> Bool {
    if zone.isEmpty || zone == "Z" {
        minutes = 0
        return true
    }
    let sign: Int
    if zone.hasPrefix("+") { sign = 1 } else if zone.hasPrefix("-") { sign = -1 } else { return false }
    let numbers = zone.dropFirst().filter(\.isNumber)
    if numbers.count == 4 {
        guard let hh = Int(numbers.prefix(2)), let mm = Int(numbers.suffix(2)), hh < 24, mm < 60 else { return false }
        minutes = sign * (hh * 60 + mm)
        return true
    }
    if numbers.count == 2 {
        guard let hh = Int(numbers), hh < 24 else { return false }
        minutes = sign * hh * 60
        return true
    }
    return false
}

private func parsePrivateKey(_ data: Data, allowSEC1: Bool = true) throws -> ParsedPrivateKey {
    if data.isEmpty { throw MFiCredentialValidationError.empty }
    if data.count > MFiCredentialLogic.maxIdentityBytes { throw MFiCredentialValidationError.tooLarge }
    guard let root = try? DER.read(data, at: 0), root.tag == 0x30, root.end == data.count else {
        throw MFiCredentialValidationError.notP256PrivateKey
    }
    let fields = try DER.children(data, of: root)
    if fields.first?.tag == 0x30 {
        if fields.count >= 2 && fields[1].tag == 0x04 {
            throw MFiCredentialValidationError.encryptedPrivateKey
        }
        throw MFiCredentialValidationError.notP256PrivateKey
    }
    guard let version = fields.first, version.tag == 0x02 else {
        throw MFiCredentialValidationError.notP256PrivateKey
    }
    let versionByte = version.valueEnd - version.valueStart == 1 ? data[version.valueStart] : 0xFF
    if versionByte == 0 && fields.count >= 3 && fields[1].tag == 0x30 && fields[2].tag == 0x04 {
        let alg = try DER.children(data, of: fields[1])
        guard let oid = alg.first, oid.tag == 0x06 else { throw MFiCredentialValidationError.notP256PrivateKey }
        let oidBytes = data.subdata(in: oid.valueStart..<oid.valueEnd)
        guard oidBytes == Data(MFiOID.ecPublicKey) else {
            throw MFiCredentialValidationError.notP256PrivateKey
        }
        if alg.count < 2 || alg[1].tag != 0x06
            || data.subdata(in: alg[1].valueStart..<alg[1].valueEnd) != Data(MFiOID.prime256v1) {
            throw MFiCredentialValidationError.notP256PrivateKey
        }
        let scalar = try p256Scalar(fromSEC1: fields[2].value(in: data))
        return ParsedPrivateKey(pkcs8: data, scalar: scalar)
    }
    if allowSEC1 && versionByte == 1 {
        let scalar = try p256Scalar(fromSEC1: data)
        return ParsedPrivateKey(pkcs8: wrapSEC1(data), scalar: scalar)
    }
    throw MFiCredentialValidationError.notP256PrivateKey
}

private func p256Scalar(fromSEC1 sec1: Data) throws -> Data {
    guard let root = try? DER.read(sec1, at: 0), root.tag == 0x30, root.end == sec1.count else {
        throw MFiCredentialValidationError.notP256PrivateKey
    }
    let fields = try DER.children(sec1, of: root)
    guard fields.count >= 2, fields[0].tag == 0x02, fields[1].tag == 0x04 else {
        throw MFiCredentialValidationError.notP256PrivateKey
    }
    let version = fields[0].value(in: sec1)
    guard version.count == 1, version[0] == 1 else { throw MFiCredentialValidationError.notP256PrivateKey }
    let raw = fields[1].value(in: sec1)
    guard !raw.isEmpty, raw.count <= 32 else { throw MFiCredentialValidationError.notP256PrivateKey }
    var scalar = [UInt8](repeating: 0, count: 32)
    scalar.replaceSubrange((32 - raw.count)..<32, with: raw)
    guard scalarIsInRange(scalar) else { throw MFiCredentialValidationError.notP256PrivateKey }
    return Data(scalar)
}

private func wrapSEC1(_ sec1: Data) -> Data {
    DER.sequence(
        DER.integer([0]),
        DER.sequence(DER.oid(MFiOID.ecPublicKey), DER.oid(MFiOID.prime256v1)),
        DER.octet(sec1)
    )
}

private func scalarIsInRange(_ scalar: [UInt8]) -> Bool {
    if scalar.count != 32 { return false }
    if scalar.allSatisfy({ $0 == 0 }) { return false }
    return compareBE(scalar, P256.orderBE) < 0
}

private func compareBE(_ lhs: [UInt8], _ rhs: [UInt8]) -> Int {
    for index in 0..<min(lhs.count, rhs.count) {
        if lhs[index] != rhs[index] { return lhs[index] < rhs[index] ? -1 : 1 }
    }
    return lhs.count == rhs.count ? 0 : (lhs.count < rhs.count ? -1 : 1)
}

// MARK: - P-256

private enum P256 {
    struct Fe: Equatable {
        var v: [UInt64]

        static let zero = Fe(v: [0, 0, 0, 0])
        static let one = Fe(v: [1, 0, 0, 0])

        var isZero: Bool { v.allSatisfy { $0 == 0 } }

        func bit(_ index: Int) -> UInt64 {
            (v[index / 64] >> UInt64(index % 64)) & 1
        }
    }

    struct Aff {
        var x: Fe
        var y: Fe
    }

    struct Jac {
        var x: Fe
        var y: Fe
        var z: Fe
    }

    static let orderBE: [UInt8] = [
        0xFF, 0xFF, 0xFF, 0xFF, 0x00, 0x00, 0x00, 0x00,
        0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
        0xBC, 0xE6, 0xFA, 0xAD, 0xA7, 0x17, 0x9E, 0x84,
        0xF3, 0xB9, 0xCA, 0xC2, 0xFC, 0x63, 0x25, 0x51,
    ]

    private static let prime = fe(be: [
        0xFF, 0xFF, 0xFF, 0xFF, 0x00, 0x00, 0x00, 0x01,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0xFF, 0xFF, 0xFF, 0xFF,
        0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
    ])

    private static let bCoeff = fe(be: [
        0x5A, 0xC6, 0x35, 0xD8, 0xAA, 0x3A, 0x93, 0xE7,
        0xB3, 0xEB, 0xBD, 0x55, 0x76, 0x98, 0x86, 0xBC,
        0x65, 0x1D, 0x06, 0xB0, 0xCC, 0x53, 0xB0, 0xF6,
        0x3B, 0xCE, 0x3C, 0x3E, 0x27, 0xD2, 0x60, 0x4B,
    ])

    private static let gx = fe(be: [
        0x6B, 0x17, 0xD1, 0xF2, 0xE1, 0x2C, 0x42, 0x47,
        0xF8, 0xBC, 0xE6, 0xE5, 0x63, 0xA4, 0x40, 0xF2,
        0x77, 0x03, 0x7D, 0x81, 0x2D, 0xEB, 0x33, 0xA0,
        0xF4, 0xA1, 0x39, 0x45, 0xD8, 0x98, 0xC2, 0x96,
    ])

    private static let gy = fe(be: [
        0x4F, 0xE3, 0x42, 0xE2, 0xFE, 0x1A, 0x7F, 0x9B,
        0x8E, 0xE7, 0xEB, 0x4A, 0x7C, 0x0F, 0x9E, 0x16,
        0x2B, 0xCE, 0x33, 0x57, 0x6B, 0x31, 0x5E, 0xCE,
        0xCB, 0xB6, 0x40, 0x68, 0x37, 0xBF, 0x51, 0xF5,
    ])

    static func basePoint(scalar: [UInt8]) -> Aff? {
        var k = Fe.zero
        for byte in scalar {
            // Big-endian scalar. Shift the field-shaped register up eight bits, then add the byte.
            k = shift8(k, or: byte)
        }
        var result: Jac?
        var base = Jac(x: gx, y: gy, z: .one)
        for index in 0..<256 {
            if k.bit(index) == 1 {
                if let current = result {
                    result = add(current, base)
                } else {
                    result = base
                }
            }
            base = double(base)
        }
        guard let result else { return nil }
        return affine(result)
    }

    static func beBytes(_ value: Fe) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(32)
        for limb in stride(from: 3, through: 0, by: -1) {
            let word = value.v[limb]
            for shift in stride(from: 56, through: 0, by: -8) {
                out.append(UInt8((word >> UInt64(shift)) & 0xFF))
            }
        }
        return out
    }

    private static func fe(be bytes: [UInt8]) -> Fe {
        var value = Fe.zero
        for byte in bytes {
            value = shift8(value, or: byte)
        }
        return value
    }

    private static func shift8(_ value: Fe, or byte: UInt8) -> Fe {
        var out = [UInt64](repeating: 0, count: 4)
        var carry = UInt64(byte)
        for index in 0..<4 {
            let word = value.v[index]
            out[index] = (word << 8) | carry
            carry = word >> 56
        }
        return Fe(v: out)
    }

    private static func add(_ a: Fe, _ b: Fe) -> Fe {
        var out = [UInt64](repeating: 0, count: 5)
        var carry: UInt64 = 0
        for index in 0..<4 {
            let (sum, overflow1) = a.v[index].addingReportingOverflow(b.v[index])
            let (sum2, overflow2) = sum.addingReportingOverflow(carry)
            out[index] = sum2
            carry = (overflow1 ? 1 : 0) + (overflow2 ? 1 : 0)
        }
        out[4] = carry
        if greaterOrEqual(out, prime) { out = subtract(out, prime) }
        return Fe(v: [out[0], out[1], out[2], out[3]])
    }

    private static func sub(_ a: Fe, _ b: Fe) -> Fe {
        if greaterOrEqual(a.v + [0], b) { 
            let diff = subtract(a.v + [0], b)
            return Fe(v: [diff[0], diff[1], diff[2], diff[3]])
        }
        let lifted = addLimbs(a.v + [0], prime)
        let diff = subtract(lifted, b)
        return Fe(v: [diff[0], diff[1], diff[2], diff[3]])
    }

    private static func mul(_ a: Fe, _ b: Fe) -> Fe {
        var wide = [UInt64](repeating: 0, count: 8)
        for i in 0..<4 {
            var carry: UInt64 = 0
            for j in 0..<4 {
                let (hi, lo) = mul64(a.v[i], b.v[j])
                let (sum, c1) = wide[i + j].addingReportingOverflow(lo)
                let (sum2, c2) = sum.addingReportingOverflow(carry)
                wide[i + j] = sum2
                var next = hi
                if c1 { next &+= 1 }
                if c2 { next &+= 1 }
                carry = next
            }
            wide[i + 4] = carry
        }
        return reduce(wide)
    }

    private static func square(_ a: Fe) -> Fe { mul(a, a) }

    private static func mulSmall(_ a: Fe, _ n: UInt64) -> Fe {
        var wide = [UInt64](repeating: 0, count: 8)
        var carry: UInt64 = 0
        for index in 0..<4 {
            let (hi, lo) = mul64(a.v[index], n)
            let (sum, c1) = lo.addingReportingOverflow(carry)
            wide[index] = sum
            var next = hi
            if c1 { next &+= 1 }
            carry = next
        }
        wide[4] = carry
        return reduce(wide)
    }

    private static func reduce(_ wide: [UInt64]) -> Fe {
        var acc = [UInt64](repeating: 0, count: 5)
        for bit in stride(from: 511, through: 0, by: -1) {
            var carry: UInt64 = 0
            for index in 0..<5 {
                let next = acc[index] >> 63
                acc[index] = (acc[index] << 1) | carry
                carry = next
            }
            let limb = wide[bit / 64]
            let extracted = (limb >> UInt64(bit % 64)) & 1
            acc[0] |= extracted
            if greaterOrEqual(acc, prime) {
                acc = subtract(acc, prime)
            }
        }
        return Fe(v: [acc[0], acc[1], acc[2], acc[3]])
    }

    private static func inv(_ value: Fe) -> Fe {
        // Fermat: a^(p-2) mod p.
        let minusTwo = subtract(prime.v + [0], fe(be: [2]))
        let exp = Fe(v: [minusTwo[0], minusTwo[1], minusTwo[2], minusTwo[3]])
        var result = Fe.one
        var base = value
        for bit in 0..<256 {
            if exp.bit(bit) == 1 { result = mul(result, base) }
            base = square(base)
        }
        return result
    }

    private static func double(_ p: Jac) -> Jac {
        if p.y.isZero || p.z.isZero { return Jac(x: .zero, y: .one, z: .zero) }
        let a = square(p.x)
        let b2 = square(p.y)
        let c = square(b2)
        let d = mulSmall(sub(square(add(p.x, b2)), add(a, c)), 2)
        let z2 = square(p.z)
        let z4 = square(z2)
        let e = mulSmall(sub(a, z4), 3)
        let f = sub(square(e), mulSmall(d, 2))
        let y3 = sub(mul(e, sub(d, f)), mulSmall(c, 8))
        let z3 = mulSmall(mul(p.y, p.z), 2)
        return Jac(x: f, y: y3, z: z3)
    }

    private static func add(_ p: Jac, _ q: Jac) -> Jac {
        if p.z.isZero { return q }
        if q.z.isZero { return p }
        let z1z1 = square(p.z)
        let z2z2 = square(q.z)
        let u1 = mul(p.x, z2z2)
        let u2 = mul(q.x, z1z1)
        let s1 = mul(p.y, mul(q.z, z2z2))
        let s2 = mul(q.y, mul(p.z, z1z1))
        if u1 == u2 {
            if s1 == s2 { return double(p) }
            return Jac(x: .zero, y: .one, z: .zero)
        }
        let h = sub(u2, u1)
        let r = sub(s2, s1)
        let h2 = square(h)
        let h3 = mul(h, h2)
        let u1h2 = mul(u1, h2)
        let x3 = sub(sub(square(r), h3), mulSmall(u1h2, 2))
        let y3 = sub(mul(r, sub(u1h2, x3)), mul(s1, h3))
        let z3 = mul(mul(p.z, q.z), h)
        return Jac(x: x3, y: y3, z: z3)
    }

    private static func affine(_ p: Jac) -> Aff? {
        if p.z.isZero { return nil }
        let invZ = inv(p.z)
        let invZ2 = square(invZ)
        let invZ3 = mul(invZ2, invZ)
        return Aff(x: mul(p.x, invZ2), y: mul(p.y, invZ3))
    }

    private static func greaterOrEqual(_ lhs: [UInt64], _ rhs: Fe) -> Bool {
        greaterOrEqual(lhs, rhs.v + [0])
    }

    private static func greaterOrEqual(_ lhs: [UInt64], _ rhs: [UInt64]) -> Bool {
        let n = max(lhs.count, rhs.count)
        for index in stride(from: n - 1, through: 0, by: -1) {
            let l = index < lhs.count ? lhs[index] : 0
            let r = index < rhs.count ? rhs[index] : 0
            if l != r { return l > r }
        }
        return true
    }

    private static func subtract(_ lhs: [UInt64], _ rhs: Fe) -> [UInt64] {
        subtract(lhs, rhs.v + [0])
    }

    private static func subtract(_ lhs: [UInt64], _ rhs: [UInt64]) -> [UInt64] {
        var out = [UInt64](repeating: 0, count: max(lhs.count, 5))
        var borrow: UInt64 = 0
        for index in 0..<out.count {
            let l = index < lhs.count ? lhs[index] : 0
            let r = index < rhs.count ? rhs[index] : 0
            let (d1, b1) = l.borrowingSub(r)
            let (d2, b2) = d1.borrowingSub(borrow)
            out[index] = d2
            borrow = (b1 ? 1 : 0) + (b2 ? 1 : 0)
        }
        return out
    }

    private static func addLimbs(_ lhs: [UInt64], _ rhs: Fe) -> [UInt64] {
        var out = [UInt64](repeating: 0, count: 5)
        var carry: UInt64 = 0
        for index in 0..<4 {
            let l = index < lhs.count ? lhs[index] : 0
            let (s1, c1) = l.addingReportingOverflow(rhs.v[index])
            let (s2, c2) = s1.addingReportingOverflow(carry)
            out[index] = s2
            carry = (c1 ? 1 : 0) + (c2 ? 1 : 0)
        }
        let high = lhs.count > 4 ? lhs[4] : 0
        out[4] = high &+ carry
        return out
    }

    private static func mul64(_ a: UInt64, _ b: UInt64) -> (hi: UInt64, lo: UInt64) {
        let a0 = a & 0xFFFF_FFFF
        let a1 = a >> 32
        let b0 = b & 0xFFFF_FFFF
        let b1 = b >> 32
        let p00 = a0 * b0
        let p01 = a0 * b1
        let p10 = a1 * b0
        let p11 = a1 * b1
        let mid = (p00 >> 32) + (p01 & 0xFFFF_FFFF) + (p10 & 0xFFFF_FFFF)
        let lo = (p00 & 0xFFFF_FFFF) | ((mid & 0xFFFF_FFFF) << 32)
        let hi = p11 + (p01 >> 32) + (p10 >> 32) + (mid >> 32)
        return (hi, lo)
    }
}

private extension UInt64 {
    func borrowingSub(_ other: UInt64) -> (partialValue: UInt64, borrow: Bool) {
        let (diff, overflow) = subtractingReportingOverflow(other)
        return (diff, overflow)
    }
}

// MARK: - Deflate tables

private struct HuffCode {
    var symbol: Int
    var code: Int
    var length: Int
}

private struct BitReader {
    var bytes: [UInt8]
    var bitPos = 0

    mutating func readLSB(_ count: Int) -> Int? {
        var value = 0
        for shift in 0..<count {
            guard let bit = next() else { return nil }
            value |= bit << shift
        }
        return value
    }

    mutating func next() -> Int? {
        let index = bitPos / 8
        if index >= bytes.count { return nil }
        let bit = Int((bytes[index] >> UInt8(bitPos % 8)) & 1)
        bitPos += 1
        return bit
    }

    mutating func align() {
        if bitPos % 8 != 0 { bitPos = ((bitPos + 7) / 8) * 8 }
    }

    mutating func readBytes(_ count: Int) -> [UInt8]? {
        let index = bitPos / 8
        if index + count > bytes.count { return nil }
        bitPos += count * 8
        return Array(bytes[index..<(index + count)])
    }

    mutating func symbol(_ codes: [HuffCode]) -> Int? {
        var acc = 0
        for length in 1...15 {
            guard let bit = next() else { return nil }
            acc = (acc << 1) | bit
            for entry in codes where entry.length == length && entry.code == acc {
                return entry.symbol
            }
        }
        return nil
    }
}

private func canonical(_ lengths: [Int]) -> [HuffCode]? {
    var count = [Int](repeating: 0, count: 16)
    for length in lengths where length > 0 {
        if length > 15 { return nil }
        count[length] += 1
    }
    var next = [Int](repeating: 0, count: 16)
    var code = 0
    for bits in 1...15 {
        code = (code + count[bits - 1]) << 1
        if code > 0xFFFF { return nil }
        next[bits] = code
    }
    var codes: [HuffCode] = []
    for (symbol, length) in lengths.enumerated() where length > 0 {
        codes.append(HuffCode(symbol: symbol, code: next[length], length: length))
        next[length] += 1
    }
    return codes
}

private let fixedLiteralCodes: [HuffCode] = {
    var lengths = [Int](repeating: 8, count: 144)
    lengths.append(contentsOf: [Int](repeating: 9, count: 112))
    lengths.append(contentsOf: [Int](repeating: 7, count: 24))
    lengths.append(contentsOf: [Int](repeating: 8, count: 8))
    return canonical(lengths) ?? []
}()

private let fixedDistanceCodes: [HuffCode] = {
    canonical([Int](repeating: 5, count: 32)) ?? []
}()

private let lengthExtra = [
    0, 0, 0, 0, 0, 0, 0, 0,
    1, 1, 1, 1, 2, 2, 2, 2,
    3, 3, 3, 3, 4, 4, 4, 4,
    5, 5, 5, 5, 0,
]
private let lengthBase = [
    3, 4, 5, 6, 7, 8, 9, 10,
    11, 13, 15, 17, 19, 23, 27, 31,
    35, 43, 51, 59, 67, 83, 99, 115,
    131, 163, 195, 227, 258,
]
private let distExtra = [
    0, 0, 0, 0, 1, 1, 2, 2,
    3, 3, 4, 4, 5, 5, 6, 6,
    7, 7, 8, 8, 9, 9, 10, 10,
    11, 11, 12, 12, 13, 13,
]
private let distBase = [
    1, 2, 3, 4, 5, 7, 9, 13,
    17, 25, 33, 49, 65, 97, 129, 193,
    257, 385, 513, 769, 1025, 1537, 2049, 3073,
    4097, 6145, 8193, 12289, 16385, 24577,
]

private let codeLengthOrder = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

private func dynamicTrees(reader: inout BitReader) -> (lit: [HuffCode], dist: [HuffCode])? {
    guard let hlit = reader.readLSB(5), let hdist = reader.readLSB(5), let hclen = reader.readLSB(4) else { return nil }
    let litCount = hlit + 257
    let distCount = hdist + 1
    let codeCount = hclen + 4
    if litCount > 286 || distCount > 32 || codeCount > 19 { return nil }
    var clLengths = [Int](repeating: 0, count: 19)
    for index in 0..<codeCount {
        guard let length = reader.readLSB(3) else { return nil }
        clLengths[codeLengthOrder[index]] = length
    }
    guard let clCodes = canonical(clLengths) else { return nil }
    var lengths: [Int] = []
    lengths.reserveCapacity(litCount + distCount)
    while lengths.count < litCount + distCount {
        guard let symbol = reader.symbol(clCodes) else { return nil }
        if symbol < 16 {
            lengths.append(symbol)
        } else if symbol == 16 {
            guard let extra = reader.readLSB(2), let previous = lengths.last else { return nil }
            lengths.append(contentsOf: [Int](repeating: previous, count: extra + 3))
        } else if symbol == 17 {
            guard let extra = reader.readLSB(3) else { return nil }
            lengths.append(contentsOf: [Int](repeating: 0, count: extra + 3))
        } else if symbol == 18 {
            guard let extra = reader.readLSB(7) else { return nil }
            lengths.append(contentsOf: [Int](repeating: 0, count: extra + 11))
        } else {
            return nil
        }
    }
    if lengths.count != litCount + distCount { return nil }
    guard let lit = canonical(Array(lengths.prefix(litCount))),
          let dist = canonical(Array(lengths.suffix(distCount))) else { return nil }
    return (lit, dist)
}

private func inflateCodes(
    reader: inout BitReader,
    lit: [HuffCode],
    dist: [HuffCode],
    output: inout [UInt8],
    maxOutput: Int
) -> Bool {
    while true {
        guard let symbol = reader.symbol(lit) else { return false }
        if symbol < 256 {
            if output.count >= maxOutput { return false }
            output.append(UInt8(symbol))
        } else if symbol == 256 {
            return true
        } else {
            let lengthIndex = symbol - 257
            if lengthIndex < 0 || lengthIndex >= lengthBase.count { return false }
            guard let extra = reader.readLSB(lengthExtra[lengthIndex]) else { return false }
            let length = lengthBase[lengthIndex] + extra
            guard let distSymbol = reader.symbol(dist) else { return false }
            if distSymbol < 0 || distSymbol >= distBase.count { return false }
            guard let distExtraBits = reader.readLSB(distExtra[distSymbol]) else { return false }
            let distance = distBase[distSymbol] + distExtraBits
            if distance <= 0 || distance > output.count || output.count + length > maxOutput { return false }
            for _ in 0..<length {
                output.append(output[output.count - distance])
            }
        }
    }
}
