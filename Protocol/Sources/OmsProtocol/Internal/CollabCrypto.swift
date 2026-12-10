import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// RFC 4648 section 5 base64url without padding (spec 1.1).
enum Base64Url {
    struct DecodingError: Error {}

    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_".utf8)

    private static let lookup: [Int8] = {
        var table = [Int8](repeating: -1, count: 256)
        for (index, byte) in alphabet.enumerated() { table[Int(byte)] = Int8(index) }
        return table
    }()

    static func encode(_ data: Data) -> String {
        let bytes = [UInt8](data)
        var out: [UInt8] = []
        out.reserveCapacity((bytes.count * 4 + 2) / 3)
        var i = 0
        while i + 3 <= bytes.count {
            let n = UInt32(bytes[i]) << 16 | UInt32(bytes[i + 1]) << 8 | UInt32(bytes[i + 2])
            out.append(alphabet[Int(n >> 18 & 63)])
            out.append(alphabet[Int(n >> 12 & 63)])
            out.append(alphabet[Int(n >> 6 & 63)])
            out.append(alphabet[Int(n & 63)])
            i += 3
        }
        let rest = bytes.count - i
        if rest == 1 {
            let n = UInt32(bytes[i]) << 16
            out.append(alphabet[Int(n >> 18 & 63)])
            out.append(alphabet[Int(n >> 12 & 63)])
        } else if rest == 2 {
            let n = UInt32(bytes[i]) << 16 | UInt32(bytes[i + 1]) << 8
            out.append(alphabet[Int(n >> 18 & 63)])
            out.append(alphabet[Int(n >> 12 & 63)])
            out.append(alphabet[Int(n >> 6 & 63)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// Strict decode (java.util.Base64 URL decoder): only the URL alphabet, optional correct padding.
    static func decode(_ text: String) throws -> Data {
        var chars = Array(text.utf8)
        // Optional padding, as Java accepts it: only at the end and only to a multiple of 4.
        if let firstPad = chars.firstIndex(of: UInt8(ascii: "=")) {
            let padding = chars.count - firstPad
            guard chars[firstPad...].allSatisfy({ $0 == UInt8(ascii: "=") }), padding <= 2, chars.count % 4 == 0 else {
                throw DecodingError()
            }
            chars.removeLast(padding)
            guard chars.count % 4 + padding == 4 else { throw DecodingError() }
        }
        guard chars.count % 4 != 1 else { throw DecodingError() }
        var out = Data()
        out.reserveCapacity(chars.count * 3 / 4)
        var buffer: UInt32 = 0
        var bits = 0
        for char in chars {
            let value = lookup[Int(char)]
            guard value >= 0 else { throw DecodingError() }
            buffer = buffer << 6 | UInt32(value)
            bits += 6
            if bits >= 8 {
                bits -= 8
                out.append(UInt8(buffer >> UInt32(bits) & 0xFF))
            }
        }
        return out
    }
}

/// A frame failed authentication or was malformed (javax `GeneralSecurityException`).
struct CollabCryptoError: Error, Equatable {
    let message: String
}

/// AES-256-GCM sealing of collab frames (spec 3.1): `IV(12) ∥ ciphertext ∥ tag(16)`, no AAD.
/// A fresh random IV is drawn for every frame; IVs are never reused.
final class RoomCipher: @unchecked Sendable {
    static let keyBytes = 32
    static let ivBytes = 12
    static let tagBytes = 16

    private let key: SymmetricKey

    init(key: Data) {
        precondition(key.count == Self.keyBytes, "Room key must be \(Self.keyBytes) bytes")
        self.key = SymmetricKey(data: key)
    }

    static func randomIv() -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<ivBytes).map { _ in UInt8.random(in: 0...255, using: &generator) })
    }

    func seal(_ plaintext: Data, iv: Data = RoomCipher.randomIv()) -> Data {
        precondition(iv.count == Self.ivBytes, "IV must be \(Self.ivBytes) bytes")
        do {
            let nonce = try AES.GCM.Nonce(data: iv)
            let box = try AES.GCM.seal(plaintext, using: key, nonce: nonce)
            return iv + box.ciphertext + box.tag
        } catch {
            preconditionFailure("AES-GCM seal failed: \(error)")
        }
    }

    /// - Throws: `CollabCryptoError` when the frame is too short or authentication fails.
    func open(_ sealed: Data) throws -> Data {
        let bytes = Data(sealed)
        guard bytes.count > Self.ivBytes else { throw CollabCryptoError(message: "Sealed frame too short") }
        guard bytes.count >= Self.ivBytes + Self.tagBytes else { throw CollabCryptoError(message: "Sealed frame too short") }
        do {
            let nonce = try AES.GCM.Nonce(data: bytes.prefix(Self.ivBytes))
            let ciphertext = bytes.dropFirst(Self.ivBytes).dropLast(Self.tagBytes)
            let tag = bytes.suffix(Self.tagBytes)
            let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
            return try AES.GCM.open(box, using: key)
        } catch {
            throw CollabCryptoError(message: "Tag mismatch")
        }
    }
}

/// `[u32 BE peerId][sealed]` relay envelope (spec 2.2).
enum Envelope {
    struct Unpacked {
        let peerId: Int64
        let sealed: Data
    }

    static func pack(_ sealed: Data, peerId: UInt32 = 0) -> Data {
        var out = Data([UInt8(peerId >> 24 & 0xFF), UInt8(peerId >> 16 & 0xFF), UInt8(peerId >> 8 & 0xFF), UInt8(peerId & 0xFF)])
        out.append(sealed)
        return out
    }

    /// Nil for envelopes shorter than the 4-byte header (they are ignored).
    static func unpack(_ data: Data) -> Unpacked? {
        let bytes = [UInt8](data)
        guard bytes.count >= 4 else { return nil }
        let peer = UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3])
        return Unpacked(peerId: Int64(peer), sealed: Data(bytes[4...]))
    }
}
