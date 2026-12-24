import Foundation
import OSMatesMobileDevice
import OSMatesMobileDomain
import Security
import SwiftASN1

extension TLSIdentity {
    // The certificate is made anew each time.
    public init(key: SecKey) throws(KeyFailure) {
        guard let der = try? Self.certificate(for: key),
            let certificate = SecCertificateCreateWithData(nil, der as CFData),
            let identity = SecIdentityCreate(nil, certificate, key)
        else { throw .unavailable }
        try self.init(identity)
    }

    // RFC 5280, by hand: swift-certificates would bring BoringSSL into the app, and with it export documents (ADR-0281).
    private static func certificate(for key: SecKey) throws -> Data {
        guard let point = try SecKeyCopyPublicKey(key)?.point() else { throw KeyFailure.unavailable }
        var body = DER.Serializer()
        try body.appendConstructedNode(identifier: .sequence) { body in
            // Version 3.
            try body.serialize(2, explicitlyTaggedWithTagNumber: 0, tagClass: .contextSpecific)
            try body.serialize(Int64.random(in: 1...Int64.max))
            try algorithm(in: &body)
            try name(in: &body)
            try body.appendConstructedNode(identifier: .sequence) {
                try $0.serialize(UTCTime(year: 2026, month: 1, day: 1, hours: 0, minutes: 0, seconds: 0))
                // What RFC 5280 gives a certificate without an end.
                try $0.serialize(
                    GeneralizedTime(
                        year: 9999, month: 12, day: 31, hours: 23, minutes: 59, seconds: 59, fractionalSeconds: 0))
            }
            try name(in: &body)
            try body.appendConstructedNode(identifier: .sequence) {
                try $0.serializeSequenceOf([
                    ASN1ObjectIdentifier.AlgorithmIdentifier.idEcPublicKey, .NamedCurves.secp256r1,
                ])
                try $0.serialize(ASN1BitString(bytes: ArraySlice(point)))
            }
            try body.serialize(explicitlyTaggedWithTagNumber: 3, tagClass: .contextSpecific) {
                try $0.appendConstructedNode(identifier: .sequence) { extensions in
                    // Basic constraints: no authority.
                    try add([2, 5, 29, 19], isCritical: true, to: &extensions) {
                        $0.appendConstructedNode(identifier: .sequence) { _ in }
                    }
                    // Key usage: digital signature.
                    try add([2, 5, 29, 15], isCritical: true, to: &extensions) {
                        try $0.serialize(ASN1BitString(bytes: [0x80], paddingBits: 7))
                    }
                    // Extended key usage: client authentication.
                    try add([2, 5, 29, 37], isCritical: false, to: &extensions) {
                        try $0.serializeSequenceOf([[1, 3, 6, 1, 5, 5, 7, 3, 2] as ASN1ObjectIdentifier])
                    }
                }
            }
        }
        let signed = Data(body.serializedBytes)
        guard
            let signature = SecKeyCreateSignature(key, .ecdsaSignatureMessageX962SHA256, signed as CFData, nil) as Data?
        else { throw KeyFailure.unavailable }
        var certificate = DER.Serializer()
        try certificate.appendConstructedNode(identifier: .sequence) {
            $0.serializeRawBytes(signed)
            try algorithm(in: &$0)
            try $0.serialize(ASN1BitString(bytes: ArraySlice(signature)))
        }
        return Data(certificate.serializedBytes)
    }

    // ECDSA with SHA-256.
    private static func algorithm(in serializer: inout DER.Serializer) throws {
        try serializer.serializeSequenceOf([[1, 2, 840, 10045, 4, 3, 2] as ASN1ObjectIdentifier])
    }

    // Everyone on the network can read a certificate's name.
    private static func name(in serializer: inout DER.Serializer) throws {
        try serializer.appendConstructedNode(identifier: .sequence) {
            try $0.appendConstructedNode(identifier: .set) {
                try $0.appendConstructedNode(identifier: .sequence) {
                    try $0.serialize(ASN1ObjectIdentifier.NameAttributes.commonName)
                    try $0.serialize(ASN1UTF8String("OSMates"))
                }
            }
        }
    }

    private static func add(
        _ kind: ASN1ObjectIdentifier, isCritical: Bool, to extensions: inout DER.Serializer,
        _ value: (inout DER.Serializer) throws -> Void
    ) throws {
        var content = DER.Serializer()
        try value(&content)
        try extensions.appendConstructedNode(identifier: .sequence) {
            try $0.serialize(kind)
            // DER leaves out a default.
            if isCritical { try $0.serialize(true) }
            try $0.serialize(ASN1OctetString(contentBytes: content.serializedBytes[...]))
        }
    }
}
