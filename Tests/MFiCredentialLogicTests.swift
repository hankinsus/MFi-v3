import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

//   swiftc -parse-as-library -o /tmp/mfi-credential-tests \
//     Tests/MFiCredentialLogicTests.swift Reloc/Core/Swift/MFiCredentialLogic.swift
//   /tmp/mfi-credential-tests

private var failures = 0

private func check(_ condition: Bool, _ message: String) {
    if !condition {
        failures += 1
        fputs("FAIL \(message)\n", stderr)
    }
}

private func hexData(_ hex: String) -> Data {
    var bytes: [UInt8] = []
    var buffer = ""
    for char in hex where !char.isWhitespace {
        buffer.append(char)
        if buffer.count == 2 {
            bytes.append(UInt8(buffer, radix: 16)!)
            buffer = ""
        }
    }
    return Data(bytes)
}

private enum TDER {
    static func tl(_ tag: UInt8, _ body: Data) -> Data {
        var out = Data([tag])
        if body.count < 128 {
            out.append(UInt8(body.count))
        } else if body.count < 256 {
            out.append(0x81)
            out.append(UInt8(body.count))
        } else {
            out.append(0x82)
            out.append(UInt8((body.count >> 8) & 0xFF))
            out.append(UInt8(body.count & 0xFF))
        }
        out.append(body)
        return out
    }

    static func seq(_ parts: Data...) -> Data { tl(0x30, parts.reduce(Data(), +)) }
    static func set(_ parts: Data...) -> Data { tl(0x31, parts.reduce(Data(), +)) }
    static func oid(_ body: [UInt8]) -> Data { tl(0x06, Data(body)) }
    static func octet(_ body: Data) -> Data { tl(0x04, body) }
    static func bitString(_ body: Data) -> Data { tl(0x03, Data([0x00]) + body) }
    static func utf8(_ text: String) -> Data { tl(0x0C, Data(text.utf8)) }
    static func integer(_ magnitude: [UInt8]) -> Data {
        var bytes = magnitude
        while bytes.count > 1 && bytes[0] == 0 { bytes.removeFirst() }
        if bytes.isEmpty { bytes = [0] }
        if bytes[0] & 0x80 != 0 { bytes.insert(0, at: 0) }
        return tl(0x02, Data(bytes))
    }

    static func utc(_ text: String) -> Data { tl(0x17, Data(text.utf8)) }

    static let ecPub: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01]
    static let p256: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07]
    static let sha256: [UInt8] = [0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01]
    static let cn: [UInt8] = [0x55, 0x04, 0x03]
    static let org: [UInt8] = [0x55, 0x04, 0x0A]
    static let basic: [UInt8] = [0x55, 0x1D, 0x13]
}

private func scalar(_ byte: UInt8) -> Data {
    var bytes = [UInt8](repeating: 0, count: 32)
    bytes[31] = byte
    return Data(bytes)
}

private func name(cn: String, org: String) -> Data {
    TDER.seq(
        TDER.set(TDER.seq(TDER.oid(TDER.cn), TDER.utf8(cn))),
        TDER.set(TDER.seq(TDER.oid(TDER.org), TDER.utf8(org)))
    )
}

private func certificate(cn: String, serial: [UInt8], point: Data, ca: Bool) -> Data {
    let spki = TDER.seq(
        TDER.seq(TDER.oid(TDER.ecPub), TDER.oid(TDER.p256)),
        TDER.bitString(point)
    )
    var tbsParts = [
        TDER.tl(0xA0, TDER.integer([2])),
        TDER.integer(serial),
        TDER.seq(TDER.oid(TDER.sha256), Data([0x05, 0x00])),
        name(cn: "Issuer", org: "Reloc"),
        TDER.seq(TDER.utc("240101000000Z"), TDER.utc("350101000000Z")),
        name(cn: cn, org: "Reloc"),
        spki,
    ]
    if ca {
        let bc = TDER.seq(
            TDER.oid(TDER.basic),
            Data([0x01, 0x01, 0xFF]),
            TDER.octet(TDER.seq(Data([0x01, 0x01, 0xFF])))
        )
        tbsParts.append(TDER.tl(0xA3, TDER.seq(bc)))
    }
    let tbs = TDER.seq(tbsParts.reduce(Data(), +))
    return TDER.seq(tbs, TDER.seq(TDER.oid(TDER.sha256), Data([0x05, 0x00])), TDER.bitString(Data([0x11])))
}

private func pkcs8(scalar raw: Data) -> Data {
    let sec1 = TDER.seq(TDER.integer([1]), TDER.octet(raw))
    return TDER.seq(
        TDER.integer([0]),
        TDER.seq(TDER.oid(TDER.ecPub), TDER.oid(TDER.p256)),
        TDER.octet(sec1)
    )
}

private func pem(_ label: String, _ der: Data) -> String {
    let b64 = der.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
    return "-----BEGIN \(label)-----\n\(b64)\n-----END \(label)-----\n"
}

private func storeZip(_ files: [(String, Data)]) -> Data {
    func le16(_ value: Int) -> Data { Data([UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF)]) }
    func le32(_ value: Int) -> Data {
        Data([
            UInt8(value & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 24) & 0xFF),
        ])
    }
    var locals = Data()
    var central = Data()
    for (name, content) in files {
        let nameData = Data(name.utf8)
        let offset = locals.count
        var local = Data()
        local.append(le32(0x04034B50))
        local.append(le16(20))
        local.append(le16(0))
        local.append(le16(0))
        local.append(le16(0))
        local.append(le16(0))
        local.append(le32(0))
        local.append(le32(content.count))
        local.append(le32(content.count))
        local.append(le16(nameData.count))
        local.append(le16(0))
        local.append(nameData)
        local.append(content)
        locals.append(local)
        var entry = Data()
        entry.append(le32(0x02014B50))
        entry.append(le16(20))
        entry.append(le16(20))
        entry.append(le16(0))
        entry.append(le16(0))
        entry.append(le16(0))
        entry.append(le16(0))
        entry.append(le32(0))
        entry.append(le32(content.count))
        entry.append(le32(content.count))
        entry.append(le16(nameData.count))
        entry.append(le16(0))
        entry.append(le16(0))
        entry.append(le16(0))
        entry.append(le16(0))
        entry.append(le32(0))
        entry.append(le32(offset))
        entry.append(nameData)
        central.append(entry)
    }
    var out = locals
    let cdOffset = out.count
    out.append(central)
    var eocd = Data()
    eocd.append(le32(0x06054B50))
    eocd.append(le16(0))
    eocd.append(le16(0))
    eocd.append(le16(files.count))
    eocd.append(le16(files.count))
    eocd.append(le32(central.count))
    eocd.append(le32(cdOffset))
    eocd.append(le16(0))
    out.append(eocd)
    return out
}

private func expectError(
    _ body: () throws -> Void,
    _ expected: MFiCredentialValidationError,
    _ message: String
) {
    do {
        try body()
        check(false, "\(message) did not throw")
    } catch let error as MFiCredentialValidationError {
        check(error == expected, "\(message) threw \(error)")
    } catch {
        check(false, "\(message) threw \(error)")
    }
}

private func testKnownPoint() {
    let scalar = hexData("C477F9F65C22CCE20657FAA5B2D1D8122336F851A508A1ED04E479C34985BF96")
    let point = MFiCredentialLogic.p256UncompressedPublicKey(scalar: scalar)
    let expected = hexData(
        "04B7E08AFDFE94BAD3F1DC8C734798BA1C62B3A0AD1E9EA2A38201CD0889BC7A19" +
        "3603F747959DBF7A4BB226E41928729063ADC7AE43529E61B563BBC606CC5E09"
    )
    check(point == expected, "NIST P-256 vector")

    let second = hexData("C9AFA9D845BA75166B5C215767B1D6934E50C3DB36E89B127B8A622B120F6721")
    let secondPoint = MFiCredentialLogic.p256UncompressedPublicKey(scalar: second)
    let secondExpected = hexData(
        "0460FED4BA255A9D31C961EB74C6356D68C049B8923B61FA6CE669622E60F29FB6" +
        "7903FE1008B8BC99A41AE9E95628BC64F2F1B20C2D7E9F5177A3C294D4462299"
    )
    check(secondPoint == secondExpected, "SEC2 P-256 vector")
    check(MFiCredentialLogic.p256UncompressedPublicKey(scalar: Data(repeating: 0, count: 32)) == nil, "scalar 0 rejected")
    var over = [UInt8](repeating: 0xFF, count: 32)
    check(MFiCredentialLogic.p256UncompressedPublicKey(scalar: Data(over)) == nil, "scalar above order rejected")
    over[0] = 0
    _ = over
}

private func testMatchAndMetadata() throws {
    let keyScalar = scalar(2)
    guard let point = MFiCredentialLogic.p256UncompressedPublicKey(scalar: keyScalar) else {
        check(false, "scalar 2 has a public point")
        return
    }
    let leaf = certificate(cn: "Leaf", serial: [0x80], point: point, ca: false)
    let otherPoint = MFiCredentialLogic.p256UncompressedPublicKey(scalar: scalar(4))!
    let extra = certificate(cn: "Other", serial: [0x03], point: otherPoint, ca: false)
    let caPoint = MFiCredentialLogic.p256UncompressedPublicKey(scalar: scalar(9))!
    let ca = certificate(cn: "Root", serial: [0x01], point: caPoint, ca: true)
    let key = pkcs8(scalar: keyScalar)
    // Compact PKCS#8: version, id-ecPublicKey + prime256v1, and an ECPrivateKey
    // that holds only the scalar. No public-key BIT STRING. A 32-byte scalar encodes as 67 bytes.
    check(key.count == 67, "compact PKCS#8 is 67 bytes, got \(key.count)")

    let parts = try MFiCredentialLogic.extractParts(
        from: Data((pem("CERTIFICATE", ca) + pem("CERTIFICATE", leaf) + pem("PRIVATE KEY", key)).utf8)
    )
    let validated = try MFiCredentialLogic.validate(
        certificateContainer: parts.certificateContainer!,
        privateKey: parts.privateKeyPKCS8!
    )
    check(validated.summary.subject == "CN=Leaf, O=Reloc", "subject \(validated.summary.subject)")
    check(validated.summary.serialHex == "80", "serial strips the sign padding -> \(validated.summary.serialHex)")
    check(validated.summary.validity(at: Date(timeIntervalSince1970: 1_735_689_600)) == .valid, "2025 is inside the window")
    check(validated.summary.validity(at: Date(timeIntervalSince1970: 0)) == .notYetValid, "1970 is before notBefore")
    check(validated.summary.notBefore.timeIntervalSince1970 == 1_704_067_200, "notBefore is 2024-01-01Z")
    check(validated.summary.notAfter.timeIntervalSince1970 == 2_051_222_400, "notAfter is 2035-01-01Z")

    let withExtra = try MFiCredentialLogic.extractParts(
        from: Data((pem("CERTIFICATE", extra) + pem("CERTIFICATE", leaf) + pem("EC PRIVATE KEY", TDER.seq(TDER.integer([1]), TDER.octet(keyScalar)))).utf8)
    )
    let picked = try MFiCredentialLogic.validate(
        certificateContainer: withExtra.certificateContainer!,
        privateKey: withExtra.privateKeyPKCS8!
    )
    check(picked.summary.subject.contains("CN=Leaf"), "SEC1 key selects the matching leaf")

    expectError({
        _ = try MFiCredentialLogic.validate(certificateContainer: wrapTwo(leaf, leaf), privateKey: key)
    }, .multipleMatchingLeaves, "duplicate leaf")

    expectError({
        _ = try MFiCredentialLogic.validate(certificateContainer: wrapTwo(ca, extra), privateKey: key)
    }, .keyMismatch, "key matches neither leaf")

    expectError({
        _ = try MFiCredentialLogic.validate(certificateContainer: wrapTwo(ca), privateKey: key)
    }, .noLeaf, "CA only")

    let wrongCurve = pkcs8ReplacingCurve(key)
    expectError({
        _ = try MFiCredentialLogic.validate(certificateContainer: wrapTwo(leaf), privateKey: wrongCurve)
    }, .notP256PrivateKey, "secp256k1 oid")

    expectError({
        _ = try MFiCredentialLogic.extractParts(from: Data("-----BEGIN ENCRYPTED PRIVATE KEY-----\nAAAA\n-----END ENCRYPTED PRIVATE KEY-----\n".utf8))
    }, .encryptedPrivateKey, "encrypted pem")

    let encryptedDER = TDER.seq(
        TDER.seq(TDER.oid([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x05, 0x0D])),
        TDER.octet(Data([1, 2, 3, 4]))
    )
    expectError({
        _ = try MFiCredentialLogic.extractParts(from: encryptedDER, filename: "identity.pk8")
    }, .encryptedPrivateKey, "pbes2 der")
}

private func wrapTwo(_ certs: Data...) -> Data {
    let text = certs.map { pem("CERTIFICATE", $0) }.joined()
    return (try! MFiCredentialLogic.extractParts(from: Data(text.utf8))).certificateContainer!
}

private func pkcs8ReplacingCurve(_ pkcs8: Data) -> Data {
    let curve = Data([0x06, 0x08, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07])
    let other = Data([0x06, 0x05, 0x2B, 0x81, 0x04, 0x00, 0x0A])
    guard let range = pkcs8.range(of: curve) else { return pkcs8 }
    var copy = pkcs8
    copy.replaceSubrange(range, with: other)
    return copy
}

private func testBundleAndOrder() throws {
    let importedScalar = scalar(2)
    let bundledScalar = scalar(5)
    let importedPoint = MFiCredentialLogic.p256UncompressedPublicKey(scalar: importedScalar)!
    let bundledPoint = MFiCredentialLogic.p256UncompressedPublicKey(scalar: bundledScalar)!
    let importedCert = certificate(cn: "Imported", serial: [0x22], point: importedPoint, ca: false)
    let bundledCert = certificate(cn: "Bundled", serial: [0x11], point: bundledPoint, ca: false)
    let importedKey = pkcs8(scalar: importedScalar)
    let bundledKey = pkcs8(scalar: bundledScalar)
    let importedContainer = wrapTwo(importedCert)
    let bundledContainer = wrapTwo(bundledCert)

    let zip = storeZip([
        ("MFi/certificate.p7b", importedContainer),
        ("MFi/identity.pk8", importedKey),
        ("__MACOSX/._certificate.p7b", Data([0, 1, 2])),
    ])
    let fromZip = try MFiCredentialLogic.extractParts(from: zip, filename: "creds.zip")
    check(fromZip.certificateContainer == importedContainer, "zip keeps the PKCS#7 bytes")
    check(fromZip.privateKeyPKCS8 == importedKey, "zip keeps the PKCS#8 bytes")
    let zipValidated = try MFiCredentialLogic.validate(
        certificateContainer: fromZip.certificateContainer!,
        privateKey: fromZip.privateKeyPKCS8!
    )
    check(zipValidated.summary.subject.contains("CN=Imported"), "zip validates")

    let active = MFiCredentialLogic.resolveAvailability(
        importedCertificate: importedContainer,
        importedPrivateKey: importedKey,
        bundledCertificate: bundledContainer,
        bundledPrivateKey: bundledKey
    )
    check(active.source == .imported && active.summary?.subject.contains("CN=Imported") == true, "imported wins")
    check(active.bundledAvailable && active.importedUsable, "both are usable")

    let fallback = MFiCredentialLogic.resolveAvailability(
        importedCertificate: Data([0x30, 0x00]),
        importedPrivateKey: Data([0x30, 0x00]),
        bundledCertificate: bundledContainer,
        bundledPrivateKey: bundledKey
    )
    check(fallback.source == .bundled && fallback.importedStored && !fallback.importedUsable, "broken import falls back")
    check(fallback.summary?.subject.contains("CN=Bundled") == true, "fallback summary is the bundle")

    let missing = MFiCredentialLogic.resolveAvailability(
        importedCertificate: nil,
        importedPrivateKey: nil,
        bundledCertificate: nil,
        bundledPrivateKey: nil
    )
    check(missing.source == .none && missing.summary == nil, "nothing installed")

    let preferred = MFiCredentialLogic.preferredMaterial(
        importedCertificate: importedContainer,
        importedPrivateKey: importedKey,
        bundledCertificate: bundledContainer,
        bundledPrivateKey: bundledKey
    )
    check(preferred?.source == .imported && preferred?.certificate == importedContainer, "preferred bytes are the import")

    let onlyBundle = MFiCredentialLogic.preferredMaterial(
        importedCertificate: nil,
        importedPrivateKey: nil,
        bundledCertificate: bundledContainer,
        bundledPrivateKey: bundledKey
    )
    check(onlyBundle?.source == .bundled, "bundle is used when nothing was imported")

    expectError({
        _ = try MFiCredentialLogic.extractParts(from: Data(repeating: 0x30, count: MFiCredentialLogic.maxIdentityBytes + 1))
    }, .tooLarge, "oversize der")
    expectError({
        _ = try MFiCredentialLogic.extractParts(from: Data())
    }, .empty, "empty")
}

private func testDeflate() {
    let raw = hexData("2b4acdc94fd6cd4dcbd44d494dcb492c49d54dce484dce0600")
    let inflated = MFiArchive.inflate(raw, maxOutput: 64)
    check(inflated == Data("reloc-mfi-deflate-check".utf8), "raw deflate")

    let zip = hexData(
        "504b030414000000080020397e5d8541f4e20a000000080000000f00000063657274696669636174652e70376273760d0a71710c710400504b030414000000080020397e5d5309d40b09000000070000000c0000006964656e746974792e706b38f3768d74710c710400504b0102140314000000080020397e5d8541f4e20a000000080000000f000000000000000000000080010000000063657274696669636174652e703762504b0102140314000000080020397e5d5309d40b09000000070000000c00000000000000000000008001370000006964656e746974792e706b38504b05060000000002000200770000006a0000000000"
    )
    let entries = MFiArchive.entries(in: zip)
    check(entries?.count == 2, "deflate zip entry count")
    check(entries?.first?.name == "certificate.p7b", "deflate zip cert name")
    check(entries?.first?.data == Data("CERTDATA".utf8), "deflate zip cert bytes")
    check(entries?.last?.data == Data("KEYDATA".utf8), "deflate zip key bytes")
}

@main
struct MFiCredentialLogicTestRunner {
    static func main() {
        do {
            testKnownPoint()
            try testMatchAndMetadata()
            try testBundleAndOrder()
            testDeflate()
        } catch {
            failures += 1
            fputs("FAIL unexpected \(error)\n", stderr)
        }
        if failures == 0 {
            fputs("ok\n", stdout)
            exit(0)
        }
        fputs("\(failures) failed\n", stderr)
        exit(1)
    }
}
