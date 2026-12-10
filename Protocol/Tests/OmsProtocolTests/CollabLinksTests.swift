import Foundation
import XCTest
@testable import OmsProtocol

final class CollabLinksTests: XCTestCase {
    private let fullSecret = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh-goaKjpKWmp6ipqqusra6v"

    private func error(_ input: String, file: StaticString = #filePath, line: UInt = #line) -> String? {
        do {
            _ = try CollabSessions.parseLink(input)
            XCTFail("expected an error for \(input)", file: file, line: line)
            return nil
        } catch let error as InvalidCollabLinkError {
            return error.message
        } catch {
            XCTFail("unexpected error \(error)", file: file, line: line)
            return nil
        }
    }

    /// Every accepted form in the TypeScript-generated vectors resolves to the same room, key and token.
    func testParsesEveryAcceptedVectorForm() throws {
        let accepted = Vectors.links.filter { $0.fields["error"] == nil }
        XCTAssertGreaterThanOrEqual(accepted.count, 10, "vector file should list the accepted forms")
        for testCase in accepted {
            let link = try CollabSessions.parseLink(testCase.input)
            XCTAssertEqual(testCase.fields["wsUrl"], link.roomUrl, testCase.input)
            XCTAssertEqual(testCase.fields["roomId"], link.roomId, testCase.input)
            XCTAssertEqual(Fixtures.hex(testCase.fields["key"]!), link.key, testCase.input)
            let token = testCase.fields["writeToken"]!
            if token.hasPrefix("(none") {
                XCTAssertNil(link.writeToken, testCase.input)
            } else {
                let hex = String(token.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)[0])
                XCTAssertEqual(Fixtures.hex(hex), link.writeToken, testCase.input)
            }
        }
    }

    /// Each rejected vector maps to the matching user-readable error.
    func testRejectsInvalidVectorFormsWithReadableErrors() {
        let expected = [
            "Unsupported relay URL scheme: ftp:": CollabLinks.errSchemePrefix + "ftp",
            "Collab link key must be 32 (view) or 48 (full) base64url bytes": CollabLinks.errSecretLength,
            "Collab link must contain a /r/<roomId> path": CollabLinks.errNotALink,
        ]
        let rejected = Vectors.links.filter { $0.fields["error"] != nil }
        XCTAssertEqual(Set(expected.keys), Set(rejected.map { $0.fields["error"]! }))
        for testCase in rejected {
            XCTAssertEqual(expected[testCase.fields["error"]!], error(testCase.input), testCase.input)
        }
    }

    func testAcceptsTheOmsJoinCommandPrintedForCustomRelays() throws {
        let link = try CollabSessions.parseLink("  oms join \"relay.example.com:8443/infra/oms/r/\(Fixtures.roomId).\(fullSecret)\"\n")
        XCTAssertEqual("wss://relay.example.com:8443/infra/oms/r/\(Fixtures.roomId)", link.roomUrl)
        XCTAssertEqual(Fixtures.token, link.writeToken)
        XCTAssertEqual("relay.example.com:8443/infra/oms/r/\(Fixtures.roomId).\(fullSecret)", link.raw)
    }

    func testNormalizesHostCaseIpv6AndTrailingPrefixSlashes() throws {
        let ipv6 = try CollabSessions.parseLink("ws://[::1]:7466/r/\(Fixtures.roomId).\(fullSecret)")
        XCTAssertEqual("ws://[::1]:7466/r/\(Fixtures.roomId)", ipv6.roomUrl)
        XCTAssertEqual("[::1]:7466", ipv6.relayHost)
        let prefixed = try CollabSessions.parseLink("HTTPS://user@Relay.Example:443/a//r/\(Fixtures.roomId).\(fullSecret)?x=1")
        XCTAssertEqual("wss://relay.example/a/r/\(Fixtures.roomId)", prefixed.roomUrl)
    }

    func testRejectsMissingSecretsBadCharactersAndEmptyInput() {
        XCTAssertEqual(CollabLinks.errMissingSecret, error("wss://relay.test/r/\(Fixtures.roomId)"))
        XCTAssertEqual(CollabLinks.errSecretChars, error("wss://relay.test/r/\(Fixtures.roomId)#\(fullSecret.dropLast())!"))
        XCTAssertEqual(CollabLinks.errSecretLength, error("\(Fixtures.roomId).\(fullSecret)AAAA"))
        XCTAssertEqual(CollabLinks.errEmpty, error("   "))
        XCTAssertEqual(CollabLinks.errNotALink, error("hello world"))
    }

    // Swift-port extras: the host canonicalization that replaced OkHttp.

    func testCanonicalizesIpv6AndInternationalHosts() throws {
        XCTAssertEqual("[2001:db8::1]", HostCanonicalizer.canonicalHost("[2001:0DB8:0:0:0:0:0:1]"))
        XCTAssertEqual("[::ffff:102:304]", HostCanonicalizer.canonicalHost("[::ffff:1.2.3.4]"))
        XCTAssertNil(HostCanonicalizer.canonicalHost("[1::2::3]"))
        XCTAssertEqual("xn--bcher-kva.example", HostCanonicalizer.canonicalHost("Bücher.example"))
        XCTAssertNil(HostCanonicalizer.canonicalHost("bad host"))
        let link = try CollabSessions.parseLink("wss://Bücher.example/r/\(Fixtures.roomId).\(fullSecret)")
        XCTAssertEqual("wss://xn--bcher-kva.example/r/\(Fixtures.roomId)", link.roomUrl)
    }
}

final class CollabStreamTests: XCTestCase {
    private let baseline = Vectors.streamLine("baseline")
    private let patch = Vectors.streamLine("frame").obj("patch")!

    func testAppliesVectorPatch() {
        XCTAssertEqual(Vectors.streamLine("result"), CollabStream.apply(baseline, patch))
    }

    /// Offsets count UTF-16 code units: an emoji is two units, as in JavaScript.
    func testAppendOffsetsAreUtf16Units() {
        let previous = Fixtures.json(#"{"role":"assistant","content":[{"type":"text","text":"hi 👋"}]}"#)
        let append = Fixtures.json(
            #"{"metadata":{"role":"assistant"},"contentLength":1,"changes":[{"index":0,"kind":"append","field":"text","offset":5,"text":"!","properties":{"type":"text"}}]}"#
        )
        XCTAssertEqual("hi 👋!", CollabStream.apply(previous, append)?.arr("content")?[0].asObject?.str("text"))
        let codePointOffset = Fixtures.json(JSON.encode(append).replacingOccurrences(of: "\"offset\":5", with: "\"offset\":4"))
        XCTAssertNil(CollabStream.apply(previous, codePointOffset))
    }

    func testInvalidPatchesReturnNil() {
        func mutated(_ from: String, _ to: String) -> JSONObject {
            Fixtures.json(JSON.encode(patch).replacingOccurrences(of: from, with: to))
        }
        // Append offset does not match the baseline text length.
        XCTAssertNil(CollabStream.apply(baseline, mutated("\"offset\":3", "\"offset\":2")))
        // Change index outside contentLength.
        XCTAssertNil(CollabStream.apply(baseline, mutated("\"index\":2", "\"index\":3")))
        // contentLength grows without a replacement for the new slot.
        XCTAssertNil(CollabStream.apply(baseline, mutated("\"contentLength\":3", "\"contentLength\":4")))
        // Unknown change kind.
        XCTAssertNil(CollabStream.apply(baseline, mutated("\"kind\":\"replace\"", "\"kind\":\"splice\"")))
    }
}

final class CollabCryptoTests: XCTestCase {
    private let cipher = RoomCipher(key: Fixtures.key)
    private let fixedIv = Fixtures.hex("000102030405060708090a0b")

    /// Guest frames encode to the exact plaintext the TypeScript guest produces (optional fields omitted).
    func testGuestFramesMatchVectorPlaintexts() {
        let byName = Dictionary(uniqueKeysWithValues: Vectors.seals.map { ($0.name, $0) })
        XCTAssertEqual(
            byName["guest hello (full link, paged history)"]?.plaintext,
            JSON.encode(GuestFrames.hello(name: "android", writeToken: Fixtures.token))
        )
        XCTAssertEqual(byName["guest prompt"]?.plaintext, JSON.encode(GuestFrames.prompt("héllo 👋")))
        XCTAssertEqual(
            byName["guest ui-response cancel (value omitted)"]?.plaintext,
            JSON.encode(GuestFrames.uiResponse(reqId: 7, value: nil))
        )
        XCTAssertEqual(byName["guest snapshot-ack"]?.plaintext, JSON.encode(GuestFrames.snapshotAck(chunks: 1)))
        XCTAssertEqual(#"{"t":"hello","proto":5,"name":"android","history":"paged"}"#, JSON.encode(GuestFrames.hello(name: "android", writeToken: nil)))
    }

    func testSealsAndEnvelopesMatchVectorsByteForByte() {
        let guestCases = Vectors.seals.filter { $0.name.hasPrefix("guest") }
        XCTAssertEqual(4, guestCases.count)
        for testCase in guestCases {
            let sealed = cipher.seal(Data(testCase.plaintext.utf8), iv: fixedIv)
            XCTAssertEqual(testCase.sealed, sealed, testCase.name)
            XCTAssertEqual(testCase.envelope, Envelope.pack(sealed), testCase.name)
        }
    }

    func testOpensTargetedHostEnvelope() throws {
        let hostCases = Vectors.seals.filter { $0.name.hasPrefix("host") }
        XCTAssertEqual(1, hostCases.count)
        let testCase = hostCases[0]
        let envelope = try XCTUnwrap(Envelope.unpack(testCase.envelope))
        XCTAssertEqual(3, envelope.peerId)
        XCTAssertEqual(testCase.plaintext, String(decoding: try cipher.open(envelope.sealed), as: UTF8.self))
        XCTAssertEqual(HostFrame.uiRequestEnd(reqId: 7), HostFrames.decode(testCase.plaintext))
    }

    func testRejectsTamperedWrongKeyAndTruncatedFrames() {
        let sealed = Vectors.seals[0].sealed
        var tampered = [UInt8](sealed)
        tampered[tampered.count - 1] ^= 1
        XCTAssertThrowsError(try cipher.open(Data(tampered)))
        XCTAssertThrowsError(try RoomCipher(key: Data(count: 32)).open(sealed))
        XCTAssertThrowsError(try cipher.open(sealed.prefix(12)))
        XCTAssertNil(Envelope.unpack(Data([0, 0, 0])))
    }

    func testProductionSealUsesFreshIvs() throws {
        let plaintext = Data("{}".utf8)
        let a = cipher.seal(plaintext)
        let b = cipher.seal(plaintext)
        XCTAssertNotEqual(a.prefix(12), b.prefix(12), "two seals must not share an IV")
        XCTAssertEqual(plaintext, try cipher.open(a))
    }

    // Swift-port extras.

    func testBase64UrlIsStrict() throws {
        XCTAssertEqual("oKGio6SlpqeoqaqrrK2urw", Base64Url.encode(Fixtures.token))
        XCTAssertEqual(Fixtures.token, try Base64Url.decode("oKGio6SlpqeoqaqrrK2urw"))
        XCTAssertEqual(Fixtures.token, try Base64Url.decode("oKGio6SlpqeoqaqrrK2urw=="))
        XCTAssertThrowsError(try Base64Url.decode("oKGio6Sl+qeoqaqrrK2urw"))
        XCTAssertThrowsError(try Base64Url.decode("A"))
        XCTAssertThrowsError(try Base64Url.decode("AA="))
    }
}

final class JSONTests: XCTestCase {
    func testRoundTripsKeepOrderAndLiterals() {
        let text = #"{"b":1,"a":[true,null,3.0,-2e5],"s":"q\"\\\n\u0001é👋","o":{}}"#
        let value = JSON.parse(text)!
        XCTAssertEqual(#"{"b":1,"a":[true,null,3.0,-2e5],"s":"q\"\\\n\u0001é👋","o":{}}"#, JSON.encode(value))
        XCTAssertEqual(
            "{\n  \"b\": 1,\n  \"a\": [\n    true,\n    null,\n    3.0,\n    -2e5\n  ],\n  \"s\": \"q\\\"\\\\\\n\\u0001é👋\",\n  \"o\": {}\n}",
            JSON.pretty(value)
        )
        XCTAssertEqual("👋", JSON.parse(#""👋""#)?.stringValue)
        XCTAssertNil(JSON.parse("{\"a\":1,}"))
        XCTAssertNil(JSON.parse("[01]"))
    }

    func testNumberHelpersAcceptIntegralDoubles() {
        let object = Fixtures.json(#"{"a":3.0,"b":3.5,"c":"3","d":1e3,"e":9e15,"f":4294967296}"#)
        XCTAssertEqual(3, object.long("a"))
        XCTAssertNil(object.long("b"))
        XCTAssertNil(object.long("c"))
        XCTAssertEqual(1000, object.long("d"))
        XCTAssertNil(object.long("e"))
        XCTAssertNil(object.int("f"))
        XCTAssertEqual(3.5, object.double("b"))
        XCTAssertEqual(Fixtures.json(#"{"x":1,"y":2}"#), Fixtures.json(#"{"y":2,"x":1}"#))
        XCTAssertNotEqual(Fixtures.json(#"{"x":1}"#), Fixtures.json(#"{"x":1.0}"#))
    }
}
