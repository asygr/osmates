import HTTPTypes

// swift-format-ignore: NeverForceUnwrap
extension HTTPField.Name {
    public static let osmatesAgent = Self("OSMates-Agent")!
    public static let idempotencyKey = Self("Idempotency-Key")!
    public static let contentDigest = Self("Content-Digest")!
    public static let signature = Self("Signature")!
    public static let signatureInput = Self("Signature-Input")!
    public static let acceptSignature = Self("Accept-Signature")!
}
