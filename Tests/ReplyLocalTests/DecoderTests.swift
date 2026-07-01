import Foundation
import ReplyLocalCore

func runDecoderTests() {
    T.group("attributedBody: short message") {
        let blob = TypedStreamFixture.makeAttributedBody("Perfect, see you then")
        T.eq(AttributedBodyDecoder.decode(blob), "Perfect, see you then")
    }

    T.group("attributedBody: punctuation + unicode em dash") {
        let s = "Test 3 — see you @ 7:30!"
        T.eq(AttributedBodyDecoder.decode(TypedStreamFixture.makeAttributedBody(s)), s)
    }

    T.group("attributedBody: text containing 'NS' is preserved") {
        // Regression guard against the Madrid library's quirk of dropping any
        // string containing "NS" (e.g. "NSE is closed today").
        let s = "NSE is closed today"
        T.eq(AttributedBodyDecoder.decode(TypedStreamFixture.makeAttributedBody(s)), s)
    }

    T.group("attributedBody: URL") {
        let s = "https://github.com/ReagentX/Logria"
        T.eq(AttributedBodyDecoder.decode(TypedStreamFixture.makeAttributedBody(s)), s)
    }

    T.group("attributedBody: long message (lossy length-marker path)") {
        let s = String(repeating: "Sed nibh velit, ", count: 20) // 320 bytes > 128
        T.eq(AttributedBodyDecoder.decode(TypedStreamFixture.makeAttributedBody(s)), s)
    }

    T.group("attributedBody: invalid blob returns nil") {
        T.expect(AttributedBodyDecoder.decode(Data([0x00, 0x01, 0x02, 0x03])) == nil)
    }

    T.group("attributedBody: no start pattern throws") {
        do {
            _ = try AttributedBodyDecoder.parse([0x00, 0x10, 0x20, 0x30])
            T.expect(false, "expected noStartPattern to throw")
        } catch let error as AttributedBodyDecoder.DecodeError {
            T.eq(error, .noStartPattern)
        } catch {
            T.expect(false, "unexpected error: \(error)")
        }
    }
}
