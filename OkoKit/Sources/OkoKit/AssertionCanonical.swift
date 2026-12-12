import CryptoKit
import Foundation

/// Builds the canonical client data signed by App Attest assertions.
///
/// ```
/// OKO1
/// <canonical_target>
/// <sha256_hex_of_body>
/// <timestamp_ms>
/// ```
public enum AssertionCanonical {
    public static let chatTarget = "chat"

    public static func ttsTarget(voice: String, language: String) -> String {
        "tts?voice=\(voice)&language=\(language)"
    }

    public static func canonicalString(target: String, body: Data, timestampMs: Int64) -> String {
        ["OKO1", target, sha256Hex(body), String(timestampMs)].joined(separator: "\n")
    }

    /// `SHA256(canonical_string)`, passed to `generateAssertion(_:clientDataHash:)`.
    public static func clientDataHash(target: String, body: Data, timestampMs: Int64) -> Data {
        let canonical = canonicalString(target: target, body: body, timestampMs: timestampMs)
        return Data(SHA256.hash(data: Data(canonical.utf8)))
    }

    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
